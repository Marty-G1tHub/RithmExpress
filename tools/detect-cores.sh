#!/usr/bin/env bash
# 只读检测本机代理核心：xray / sing-box / hysteria2 的二进制、版本、systemd 单元、配置文件路径，
# 以及配置里是否已有 RithmExpress 钉死规则、规则顺序/语义是否有隐患、是否有 WARP/WireGuard 类出站。
#   tools/detect-cores.sh            人类可读
#   tools/detect-cores.sh --brief    精简
#   tools/detect-cores.sh --tsv      机器可读：core<TAB>config<TAB>unit<TAB>pinned(0/1)
# 不假设任何特定部署的路径：先看 systemd ExecStart 的配置参数（按核心区分，sing-box 的 -D 是工作目录不算），再看常见默认路径。
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
FMT=full
case "${1:-}" in --brief) FMT=brief ;; --tsv) FMT=tsv ;; -h|--help) print_help "$0"; exit 0 ;; "") ;; *) die "未知参数: $1" ;; esac

declare -A DEF=(
  [xray]="/usr/local/etc/xray/config.json /etc/xray/config.json /usr/local/etc/v2ray/config.json /etc/v2ray/config.json"
  [sing-box]="/etc/sing-box/config.json /usr/local/etc/sing-box/config.json /etc/sing-box/config.d"
  [hysteria2]="/etc/hysteria/config.yaml /etc/hysteria/config.json /etc/hysteria2/config.yaml /usr/local/etc/hysteria/config.yaml"
)
bin_of() { case "$1" in xray) echo "xray v2ray";; sing-box) echo "sing-box";; hysteria2) echo "hysteria hysteria2";; esac; }

# systemd 单元：ExecStart 里出现该核心二进制的服务 → 提取配置路径
units_for() { # core -> "unit<TAB>config" 行
  local core=$1 u ex cfg b pat wd rec
  pat=$(bin_of "$core" | sed 's/ /|/g')
  if [ -n "${RX_UNITS_FILE:-}" ]; then  # 测试注入：unit<TAB>config[<TAB>execstart]
    while IFS=$'\t' read -r u cfg ex; do
      [ -n "$u" ] || continue
      if [ -n "${ex:-}" ]; then
        rec=$(sed 's/\\n/\n/g' <<<"$ex" | rx_execstart_pick); [ -n "$rec" ] || continue
        b=$(rx_execstart_path "$rec")
        [[ "$(basename "${b:-x}")" =~ ^($pat)$ ]] || continue
        cfg=$(rx_cfg_from_argv "$core" "$(rx_execstart_argv "$rec")")
      else
        [[ "$u $cfg" =~ ($pat) ]] || continue
      fi
      printf '%s\t%s\n' "$u" "${cfg:--}"
    done < "$RX_UNITS_FILE"
    return
  fi
  have systemctl && [ -z "$RX_ROOT" ] || return 0
  while read -r u; do
    rec=$(systemctl show -p ExecStart --value "$u" 2>/dev/null | rx_execstart_pick)
    [ -n "$rec" ] || continue
    b=$(rx_execstart_path "$rec")
    [[ "$(basename "${b:-x}")" =~ ^($pat)$ ]] || continue
    cfg=$(rx_cfg_from_argv "$core" "$(rx_execstart_argv "$rec")")
    if [ -n "$cfg" ] && [[ "$cfg" != /* ]]; then
      wd=$(systemctl show -p WorkingDirectory --value "$u" 2>/dev/null)
      [ -n "$wd" ] && cfg="${wd%/}/$cfg"
    fi
    printf '%s\t%s\n' "$u" "${cfg:--}"
  done < <(systemctl list-units --type=service --all --no-legend --plain 2>/dev/null | awk '{print $1}')
}

# 钉死审计：ok | legacy | after_other | non_direct | incomplete | none
# non_direct=钉死规则指向非 freedom/direct 出站（假钉死）；incomplete=xray 缺域名或 IP 规则；
# after_other=排在其他转发规则之后（blackhole/dns/api 等系统规则不算截胡）
JQ_XRAY_PIN='
  ([(.outbounds // [])[] | {key: (.tag // ""), value: (.protocol // "")}] | from_entries) as $proto
  | ([(.outbounds // [])[] | select(.protocol == "freedom") | .tag]) as $dir
  | (.routing.rules // []) as $rules
  | ([range(0; ($rules|length)) | select(
      (($rules[.].ruleTag // "") | startswith("rithmexpress"))
      or ((($rules[.].domain // []) | index("domain:rithmic.com")) != null)
    )]) as $rx
  | if ($rx | length) == 0 then "none"
    elif ([$rx[] | $rules[.] | select((.outboundTag // "") as $ot | ($dir | index($ot)) == null)] | length) > 0
      then "non_direct"
    elif (([$rx[] | $rules[.] | select(((.ruleTag // "") | endswith("-domain"))
            or (((.domain // []) | index("domain:rithmic.com")) != null))] | length) == 0)
      or (([$rx[] | $rules[.] | select(((.ruleTag // "") | endswith("-ip"))
            or (((.ip // []) | length) > 0))] | length) == 0)
      then "incomplete"
    else
      ([range(0; ($rules|length)) | select(
        (. as $i | ($rx | index($i)) == null)
        and ((($rules[.].inboundTag // []) | index("api")) == null)
        and (
          ((($rules[.].outboundTag // "") as $ot
            | $ot != "" and $ot != "api" and (($dir | index($ot)) == null)
              and ((["blackhole","dns","loopback"] | index($proto[$ot] // "")) == null)))
          or (($rules[.].balancerTag // "") != "")
        )
      )][0]) as $fo
      | if ($fo != null) and ($fo < ($rx | max)) then "after_other" else "ok" end
    end'

JQ_SB_PIN='
  ([(.outbounds // [])[] | {key: (.tag // ""), value: (.type // "")}] | from_entries) as $otype
  | ([(.outbounds // [])[] | select(.type == "direct") | .tag]) as $dir
  | (.route.rules // []) as $rules
  | ([range(0; ($rules|length)) | select(
      ((($rules[.].domain_suffix // []) | index("rithmic.com")) != null)
      and ($rules[.] | has("ip_cidr"))
    )]) as $leg
  | ([range(0; ($rules|length)) | select(
      $rules[.].type == "logical" and $rules[.].mode == "or"
      and ((($rules[.].rules // []) | map(.domain_suffix // []) | add // []) | index("rithmic.com")) != null
      and ((($rules[.].rules // []) | map(has("ip_cidr")) | any) == true)
    )]) as $rx
  | if (($leg | length) > 0) and ([$leg[] | $rules[.] | select((.outbound // "") as $ob | ($dir | index($ob)) == null)] | length) > 0
      then "non_direct"
    elif ($leg | length) > 0 then "legacy"
    elif ($rx | length) == 0 then "none"
    elif ([$rx[] | $rules[.] | select((.outbound // "") as $ob | ($dir | index($ob)) == null)] | length) > 0
      then "non_direct"
    else
      ([range(0; ($rules|length)) | select(
        (. as $i | ($rx | index($i)) == null)
        and ($rules[.].action? != "sniff" and $rules[.].action? != "resolve" and $rules[.].action? != "hijack-dns")
        and ((($rules[.].outbound // "") as $ob
          | $ob != "" and (($dir | index($ob)) == null)
            and ((["block","dns"] | index($otype[$ob] // "")) == null)))
      )][0]) as $fo
      | if ($fo != null) and ($fo < ($rx | max)) then "after_other" else "ok" end
    end'

pin_state() { # core file -> ok | legacy | after_other | non_direct | incomplete | none
  local core=$1 f=$2
  if [ -f "$f" ] && have jq && jq -e . "$f" >/dev/null 2>&1; then
    case "$core" in
      xray) jq -r "$JQ_XRAY_PIN" "$f" 2>/dev/null && return 0 ;;
      sing-box) jq -r "$JQ_SB_PIN" "$f" 2>/dev/null && return 0 ;;
    esac
  fi
  if [ -d "$f" ]; then
    grep -rqs '"rithmic.com"\|domain:rithmic.com\|suffix:rithmic.com' "$f" && echo ok || echo none
  else
    sed -E 's/^[[:space:]]*(#|\/\/).*//' "$f" 2>/dev/null | grep -qs '"rithmic.com"\|domain:rithmic.com\|suffix:rithmic.com' && echo ok || echo none
  fi
}

xray_conn_idle() { # file -> integer seconds (empty if not json)
  have jq && jq -e . "$1" >/dev/null 2>&1 || return 1
  jq -r '.policy.levels["0"].connIdle // 300' "$1" 2>/dev/null
}

# 钉死出站未设 IPv4 优先策略时输出提示（双栈 VPS 可能 IPv6 绕远）；无问题输出空
ipv4_hint() { # core file
  have jq && jq -e . "$2" >/dev/null 2>&1 || return 0
  case "$1" in
    xray) jq -r '
      ([.routing.rules[]? | select(((.ruleTag // "") | startswith("rithmexpress"))) | .outboundTag][0] // "") as $t
      | [.outbounds[]? | select(.tag == $t and .protocol == "freedom")
         | select((.settings.domainStrategy // "") != "UseIPv4")] | length' "$2" 2>/dev/null \
        | grep -qx '[1-9][0-9]*' && echo "    提示：钉死出站未设 settings.domainStrategy=UseIPv4，双栈 VPS 上域名连接可能走 IPv6 绕远" ;;
    sing-box) jq -r '
      ([.route.rules[]? | select(.type == "logical" and .mode == "or") | .outbound][0] // "") as $t
      | [.outbounds[]? | select(.tag == $t and .type == "direct")
         | select((.domain_strategy // "") != "ipv4_only" and (.inet4_bind_address // "") == "")] | length' "$2" 2>/dev/null \
        | grep -qx '[1-9][0-9]*' && echo "    提示：钉死出站未设 domain_strategy=ipv4_only，双栈 VPS 上域名连接可能走 IPv6 绕远" ;;
  esac
  return 0
}

has_tunnel_out() { grep -qsiE '"(wireguard|warp)|wireguard|warp' "$1"; }

found=0
for core in xray sing-box hysteria2; do
  bins=""; for b in $(bin_of "$core"); do p=$(command -v "$b" 2>/dev/null) && bins+="$p "; done
  [ -n "$RX_ROOT" ] && bins=""   # 测试模式不看真实 PATH
  ver=""
  if [ -n "$bins" ]; then
    b1=${bins%% *}
    case "$core" in xray) ver=$("$b1" version 2>/dev/null | head -1);; sing-box) ver=$("$b1" version 2>/dev/null | head -1);; hysteria2) ver=$("$b1" version 2>/dev/null | grep -iE 'version' | head -1);; esac
  fi
  declare -A seen=(); rows=()
  while IFS=$'\t' read -r u c; do [ -n "$u" ] || continue; rows+=("$u"$'\t'"$c"); [ "$c" != - ] && seen[$c]=1; done < <(units_for "$core")
  for c in ${DEF[$core]}; do [ -e "$RX_ROOT$c" ] && [ -z "${seen[$c]:-}" ] && rows+=("-"$'\t'"$c") && seen[$c]=1; done
  [ -z "$bins" ] && [ ${#rows[@]} -eq 0 ] && { [ "$FMT" = full ] && log "$core: 未发现"; unset seen; continue; }
  found=1
  [ "$FMT" = tsv ] || log "$core: ${bins:-（未在 PATH 中）}${ver:+ — $ver}"
  for r in "${rows[@]}"; do
    u=${r%%$'\t'*}; c=${r#*$'\t'}; f="$RX_ROOT$c"; st=none; [ "$c" != - ] && [ -e "$f" ] && st=$(pin_state "$core" "$f")
    pin=0; [ "$st" != none ] && pin=1
    if [ "$FMT" = tsv ]; then printf '%s\t%s\t%s\t%s\n' "$core" "$c" "$u" "$pin"; continue; fi
    case "$st" in
      ok)          pdesc="已有" ;;
      legacy)      pdesc="已有（旧版 AND 规则，建议重新 pin --apply 升级为 logical/or）" ;;
      after_other) pdesc="已有（警告：排在其他非直连分流规则之后，可能被截胡）" ;;
      non_direct)  pdesc="已有（警告：钉死规则指向非直连出站，等于没钉死，请改指 freedom/direct 出站）" ;;
      incomplete)  pdesc="已有（警告：规则不完整，缺域名或缺 IP 规则，纯 IP/纯域名连接会漏过）" ;;
      *)           pdesc="无" ;;
    esac
    printf '    配置 %-45s 单元 %-28s 钉死规则: %s\n' "$c" "$u" "$pdesc"
    if [ "$FMT" = full ] && [ "$c" != - ] && [ -f "$f" ]; then
      [ "$st" != none ] && ipv4_hint "$core" "$f"
      has_tunnel_out "$f" && echo "    提示：此配置含 WARP/WireGuard 类出站——钉死规则须排在把流量导向它的规则之前（pin-cores.sh 会插到最前）"
      if [ "$core" = xray ]; then
        idle=$(xray_conn_idle "$f" || true)
        if [[ "$idle" =~ ^[0-9]+$ ]] && [ "$idle" -lt 600 ]; then
          echo "    提示：Xray policy.levels.0.connIdle=${idle}s（默认 300s），长时间无双向流量的下单/仓位连接可能被主动断开，可按需调大"
        fi
      fi
    fi
  done
  unset seen
done
if [ "$FMT" = full ] && ! fake_mode && have ip; then
  v6=$(ip -6 route show default 2>/dev/null | head -1 || true)
  [ -n "$v6" ] && log "提示：本机存在全局 IPv6 默认路由，双栈 VPS 建议检查直连出站策略（避免 IPv6 绕远）"
fi
[ $found = 1 ] || { [ "$FMT" = tsv ] || log "未检测到 xray / sing-box / hysteria2（只用 sysctl 调优与客户端规则也可以）"; }
exit 0
