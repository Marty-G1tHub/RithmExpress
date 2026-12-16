#!/usr/bin/env bash
# 把 Rithmic / ATAS “直连钉死”规则插入（或移除）本机 xray / sing-box 服务端配置：
# 保证行情流量从 VPS 本机直出，不被后面的 WARP / WireGuard / 上游代理规则抢走。可回滚、幂等。
#
#   tools/pin-cores.sh --check                    # 只读：检测核心与配置，显示将做的改动（默认）
#   tools/pin-cores.sh --apply  [--restart]       # 备份 → 插入/更新规则 → 校验（xray -test / sing-box check）→ 写回
#   tools/pin-cores.sh --remove [--restart]       # 备份 → 移除本工具加的规则（及自动添加的直连出站）→ 校验 → 写回
# 选项：
#   --core xray|sing-box   只处理这个核心（默认：detect-cores 检测到的全部 JSON 配置）
#   --config PATH          指定配置文件（需配合 --core）
#   --outbound TAG         直连出站 tag（默认自动：xray 第一个 freedom / sing-box 第一个 direct；没有则添加 tag=rx-direct）
#   --restart              写回后 systemctl restart 对应单元（默认不重启，只提示）
#   --unit NAME            指定 systemd 单元（默认用检测结果）
# Hysteria2 用 YAML ACL，本工具不自动改：用 tools/gen-core-snippets.sh --core hysteria2 生成后手动加入。
# 备份：/var/backups/rithmexpress/<时间戳>/。注意：写回时 JSON 会被 jq 重新排版（内容不变；原文件在备份里）。
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
MODE=check; CORE=""; CFG=""; OUTB=""; RESTART=0; UNIT=""
TMP_CLEANUP=""
trap '[ -n "${TMP_CLEANUP:-}" ] && rm -f "$TMP_CLEANUP"' EXIT
while [ $# -gt 0 ]; do
  case "$1" in
    --check) MODE=check ;; --apply) MODE=apply ;; --remove|--uninstall) MODE=remove ;;
    --core) CORE="${2:?}"; shift ;; --config) CFG="${2:?}"; shift ;; --outbound) OUTB="${2:?}"; shift ;;
    --restart) RESTART=1 ;; --unit) UNIT="${2:?}"; shift ;;
    -h|--help) print_help "$0"; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac; shift
done
have jq || die "需要 jq（apt install -y jq）"
[ -z "$CFG" ] || [ -n "$CORE" ] || die "--config 需要同时给 --core"
D=$(domains | jq -Rn '[inputs]'); C=$(cidrs | jq -Rn '[inputs]')
RX_TAG=rithmexpress

# ---- jq 程序：xray ----
# 我们的规则：ruleTag 以 "rithmexpress" 开头（-domain / -ip；Xray 要求 ruleTag 唯一）（Xray 支持 ruleTag；老版本忽略未知字段）
JQ_XRAY_STRIP='
  .routing.rules = ((.routing.rules // []) | map(select((.ruleTag // "") | startswith($rt) | not)))
  | if $added == "1" then .outbounds = ((.outbounds // []) | map(select(.tag != "rx-direct"))) else . end
  | if .routing.rules == [] then del(.routing.rules) else . end | if .routing == {} then del(.routing) else . end'
JQ_XRAY_TAG='[(.outbounds // [])[] | select(.protocol == "freedom" and (.tag // "") != "")][0].tag // ""'
JQ_XRAY_ADD='
  (if $mkout == "1" then .outbounds = ((.outbounds // []) + [{tag:"rx-direct",protocol:"freedom",settings:{domainStrategy:"UseIPv4"}}]) else . end)
  | .routing = (.routing // {})
  | .routing.rules = ([{type:"field",ruleTag:($rt+"-domain"),domain:($d|map("domain:"+.)),outboundTag:$t},
                       {type:"field",ruleTag:($rt+"-ip"),ip:$c,outboundTag:$t}] + (.routing.rules // []))'
# ---- jq 程序：sing-box ----
# sing-box 单条规则内多字段为逻辑 AND，使用 logical/or 同时独立匹配域名与纯 IP；
# 清理同时兼容 v1.0.0 旧版合并字段规则与 v1.1.0 logical/or 规则；插入时跳过开头连续的 sniff/resolve/hijack-dns 预处理动作。
JQ_SB_STRIP='
  def is_rx_sb:
    ((((.domain_suffix // []) | index("rithmic.com")) != null) and has("ip_cidr"))
    or (.type == "logical" and .mode == "or"
        and (((.rules // []) | map(.domain_suffix // []) | add // []) | index("rithmic.com")) != null
        and (((.rules // []) | map(has("ip_cidr")) | any) == true));
  .route.rules = ((.route.rules // []) | map(select(is_rx_sb | not)))
  | if $added == "1" then .outbounds = ((.outbounds // []) | map(select(.tag != "rx-direct"))) else . end
  | if .route.rules == [] then del(.route.rules) else . end | if .route == {} then del(.route) else . end'
JQ_SB_TAG='[(.outbounds // [])[] | select(.type == "direct" and (.tag // "") != "")][0].tag // ""'
JQ_SB_ADD='
  def is_sb_pre:
    (.action? == "sniff") or (.action? == "resolve") or (.action? == "hijack-dns");
  def insert_after_pre($ins):
    . as $r
    | ([range(0; length) | select(($r[.] | is_sb_pre) | not)][0] // length) as $idx
    | ($r[0:$idx] + $ins + $r[$idx:]);
  (if $mkout == "1" then .outbounds = ((.outbounds // []) + [{type:"direct",tag:"rx-direct"}]) else . end)
  | .route = (.route // {})
  | .route.rules = ((.route.rules // []) | insert_after_pre([{type:"logical",mode:"or",rules:[{domain_suffix:$d},{ip_cidr:$c}],outbound:$t}]))'
JQ_SB_LEGACY='[.route.rules[]? | select((((.domain_suffix // []) | index("rithmic.com")) != null) and has("ip_cidr"))] | length > 0'

validate() { # core file [unit] -> 0 ok / 1 fail / 2 跳过
  # 优先用 systemd 单元 ExecStart 里的二进制绝对路径（非 PATH 部署如面板安装），找不到再查 PATH
  local core=$1 f=$2 unit=${3:-} b="" vf rc rec
  if [ -n "$unit" ] && [ "$unit" != - ]; then
    rec=$(rx_unit_execstart "$unit" 2>/dev/null | rx_execstart_pick)
    [ -n "$rec" ] && b=$(rx_execstart_path "$rec")
    [ -n "$b" ] && [ -x "$b" ] || b=""
  fi
  if [ -z "$b" ]; then
    case "$core" in
      xray) b=$(command -v xray || true) ;;
      sing-box) b=$(command -v sing-box || true) ;;
      *) return 2 ;;
    esac
  fi
  [ -n "$b" ] || return 2
  vf=$(mktemp) || return 1
  case "$core" in
    xray) "$b" run -test -config "$f" >"$vf" 2>&1 ;;
    sing-box) "$b" check -c "$f" >"$vf" 2>&1 ;;
  esac
  rc=$?; [ $rc = 0 ] || sed 's/^/    /' "$vf" | tail -5
  rm -f "$vf"
  [ $rc = 0 ] && return 0 || return 1
}

process() { # core cfg unit
  local core=$1 f=$2 unit=$3 strip tagq add added=0 tag mk=0 cur new tmp b vr legacy=0
  [ -d "$f" ] && { warn "$core: $f 是目录（多文件配置），请用 --config 指定含路由规则的那个文件"; return 1; }
  [ -f "$f" ] || { warn "$core: 配置不存在 $f"; return 1; }
  if [ -L "$f" ]; then  # 软链接：备份与写回都作用于真实目标，保留链接本身
    local real; real=$(readlink -f "$f")
    [ -n "$real" ] && [ -f "$real" ] || { warn "$core: 软链接目标不存在 $f"; return 1; }
    log "$core: $f 是软链接，作用于真实文件 $real"
    f=$real
  fi
  jq -e . "$f" >/dev/null 2>&1 || { warn "$core: $f 不是纯 JSON（含注释？），跳过；请用 gen-core-snippets.sh 手动粘贴"; return 1; }
  case "$core" in
    xray) strip=$JQ_XRAY_STRIP; tagq=$JQ_XRAY_TAG; add=$JQ_XRAY_ADD ;;
    sing-box) strip=$JQ_SB_STRIP; tagq=$JQ_SB_TAG; add=$JQ_SB_ADD ;;
    *) warn "不支持自动修改: $core"; return 1 ;;
  esac
  jq -e '[.outbounds[]? | select(.tag == "rx-direct")] | length > 0' "$f" >/dev/null 2>&1 && added=1
  [ "$core" = sing-box ] && jq -e "$JQ_SB_LEGACY" "$f" >/dev/null 2>&1 && legacy=1
  cur=$(jq --arg rt "$RX_TAG" --arg added "$added" "$strip" "$f") || return 1
  if [ "$MODE" = remove ]; then new=$cur
  else
    tag=$OUTB
    if [ -n "$tag" ]; then  # 显式 --outbound 必须存在且为直连类型，防写入失效/误分流配置
      local okq
      case "$core" in
        xray) okq='[.outbounds[]? | select(.tag == $t and .protocol == "freedom")] | length > 0' ;;
        sing-box) okq='[.outbounds[]? | select(.tag == $t and .type == "direct")] | length > 0' ;;
      esac
      jq -e --arg t "$tag" "$okq" <<<"$cur" >/dev/null 2>&1 || { warn "$core: --outbound $tag 不存在或不是直连出站（xray 需 freedom / sing-box 需 direct），未改动 $f"; return 1; }
    else
      tag=$(jq -r "$tagq" <<<"$cur")
    fi
    [ -n "$tag" ] || { tag=rx-direct; mk=1; }
    new=$(jq --arg rt "$RX_TAG" --arg t "$tag" --arg mkout "$mk" --argjson d "$D" --argjson c "$C" "$add" <<<"$cur") || return 1
  fi
  if [ "$(jq -S . "$f")" = "$(jq -S . <<<"$new")" ]; then log "$core: $f 已是目标状态（无改动）"; return 0; fi
  local nd nc; nd=$(domains | wc -l); nc=$(cidrs | wc -l)
  case "$MODE" in
    check)
      if [ "$legacy" = 1 ]; then
        log "$core: $f 含旧版合并规则（AND 语义会漏纯 IP），--apply 将升级为 logical/or 并按当前清单更新（$nd 域名 / $nc 网段）"
      elif grep -q 'rithmic.com' "$f"; then
        log "$core: $f 已有钉死规则，--apply 将按当前清单更新（$nd 域名 / $nc 网段）"
      else
        log "$core: $f 将在规则最前插入钉死（$nd 域名 / $nc 网段 → 出站 ${tag:-?}$([ "$mk" = 1 ] && echo '，新建 rx-direct')）"
      fi
      return 0 ;;
  esac
  need_root
  b=$(backup_dir) || { warn "$core: 创建备份目录失败，未改动 $f"; return 1; }
  cp -a "$f" "$b/$(echo "${f#"$RX_ROOT"}" | sed 's#^/##; s#/#_#g')" || { warn "$core: 备份失败，未改动 $f"; return 1; }
  tmp="$f.rx-tmp.$$.json"
  TMP_CLEANUP="$tmp"
  if ! cp -p "$f" "$tmp" || ! jq --indent 2 . <<<"$new" >"$tmp"; then
    rm -f "$tmp"; TMP_CLEANUP=""
    warn "$core: 写入临时配置失败（磁盘满或权限不足？），未改动 $f"
    return 1
  fi
  validate "$core" "$tmp" "$unit"; vr=$?
  if [ $vr = 1 ]; then rm -f "$tmp"; TMP_CLEANUP=""; warn "$core: 新配置校验失败，未改动（原文件未动，备份 $b）"; return 1; fi
  [ $vr = 2 ] && warn "$core: 找不到 $core 二进制，跳过校验"
  if ! mv "$tmp" "$f"; then
    rm -f "$tmp"; TMP_CLEANUP=""
    warn "$core: 替换原配置失败，原文件未动（备份 $b）"
    return 1
  fi
  TMP_CLEANUP=""
  log "$core: 已$([ "$MODE" = remove ] && echo 移除 || echo 写入)钉死规则 → $f（备份 $b）"
  if [ $RESTART = 1 ] && [ -n "$unit" ] && [ "$unit" != - ] && ! fake_mode; then
    systemctl restart "$unit" && log "$core: 已重启 $unit（现有连接会断开几秒）" || warn "$core: 重启 $unit 失败，可用备份回滚: cp '$b/…' '$f'"
  else log "$core: 未重启；生效需要: systemctl restart $([ "${unit:--}" = - ] && echo "<你的单元>" || echo "$unit")（会断开现有连接几秒）"; fi
}

rc=0
if [ -n "$CFG" ]; then process "$CORE" "$CFG" "${UNIT:--}" || rc=1
else
  n=0
  while IFS=$'\t' read -r core cfg unit _pin; do
    [ -n "$CORE" ] && [ "$core" != "$CORE" ] && continue
    [ "$core" = hysteria2 ] && { log "hysteria2: $cfg —— YAML ACL 不自动修改，请用: tools/gen-core-snippets.sh --core hysteria2"; continue; }
    [ "$cfg" = - ] && continue
    n=$((n+1)); process "$core" "$RX_ROOT$cfg" "${UNIT:-$unit}" || rc=1
  done < <("$RX_HOME/tools/detect-cores.sh" --tsv)
  [ $n -gt 0 ] || log "没有可自动处理的 xray / sing-box 配置（可用 --core X --config PATH 指定）"
fi
exit $rc
