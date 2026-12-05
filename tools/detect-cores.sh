#!/usr/bin/env bash
# 只读检测本机代理核心：xray / sing-box / hysteria2 的二进制、版本、systemd 单元、配置文件路径，
# 以及配置里是否已有 RithmExpress 钉死规则、规则顺序/语义是否有隐患、是否有 WARP/WireGuard 类出站。
#   tools/detect-cores.sh            人类可读
#   tools/detect-cores.sh --brief    精简
#   tools/detect-cores.sh --tsv      机器可读：core<TAB>config<TAB>unit<TAB>pinned(0/1)
# 不假设任何特定部署的路径：先看 systemd ExecStart 的 -c/-config/--config/-confdir/-C/-D，再看常见默认路径。
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
FMT=full
case "${1:-}" in --brief) FMT=brief ;; --tsv) FMT=tsv ;; -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; "") ;; *) die "未知参数: $1" ;; esac

declare -A DEF=(
  [xray]="/usr/local/etc/xray/config.json /etc/xray/config.json /usr/local/etc/v2ray/config.json /etc/v2ray/config.json"
  [sing-box]="/etc/sing-box/config.json /usr/local/etc/sing-box/config.json /etc/sing-box/config.d"
  [hysteria2]="/etc/hysteria/config.yaml /etc/hysteria/config.json /etc/hysteria2/config.yaml /usr/local/etc/hysteria/config.yaml"
)
bin_of() { case "$1" in xray) echo "xray v2ray";; sing-box) echo "sing-box";; hysteria2) echo "hysteria hysteria2";; esac; }

# systemd 单元：ExecStart 里出现该核心二进制的服务 → 提取配置路径
units_for() { # core -> "unit<TAB>config" 行
  local core=$1 u ex cfg b pat
  pat=$(bin_of "$core" | sed 's/ /|/g')
  if [ -n "${RX_UNITS_FILE:-}" ]; then grep -E "($pat)" "$RX_UNITS_FILE" | awk -F'\t' '{print $1"\t"$2}'; return; fi  # 测试注入
  have systemctl && [ -z "$RX_ROOT" ] || return 0
  while read -r u; do
    ex=$(systemctl show -p ExecStart --value "$u" 2>/dev/null | head -1)
    b=$(grep -oE 'path=[^ ;]+' <<<"$ex" | head -1); b=${b#path=}
    [[ "$(basename "${b:-x}")" =~ ^($pat)$ ]] || continue
    cfg=$(grep -oE 'argv\[\]=[^;]*' <<<"$ex" | sed 's/argv\[\]=//' | grep -oE '(-c|-config|--config|-confdir|-C|-D)[ =][^ ]+' | head -1 | sed -E 's/^(-c|-config|--config|-confdir|-C|-D)[ =]//')
    [ -n "$cfg" ] && [[ "$cfg" != /* ]] && cfg="$(systemctl show -p WorkingDirectory --value "$u" 2>/dev/null)/$cfg"
    printf '%s\t%s\n' "$u" "${cfg:--}"
  done < <(systemctl list-units --type=service --all --no-legend --plain 2>/dev/null | awk '{print $1}')
}

JQ_XRAY_PIN='
  ([(.outbounds // [])[] | select(.protocol == "freedom") | .tag]) as $dir
  | (.routing.rules // []) as $rules
  | ([range(0; ($rules|length)) | select(
      (($rules[.].ruleTag // "") | startswith("rithmexpress"))
      or ((($rules[.].domain // []) | index("domain:rithmic.com")) != null)
    )]) as $rx
  | if ($rx | length) == 0 then "none"
    else
      ([range(0; ($rules|length)) | select(
        ($rules[.].outboundTag // "") as $ot
        | ($ot != "" and (($dir | index($ot)) == null))
      )][0]) as $fo
      | if ($fo != null) and ($rx[0] > $fo) then "after_other" else "ok" end
    end'

JQ_SB_PIN='
  ([(.outbounds // [])[] | select(.type == "direct") | .tag]) as $dir
  | (.route.rules // []) as $rules
  | ([range(0; ($rules|length)) | select(
      ((($rules[.].domain_suffix // []) | index("rithmic.com")) != null)
      and ($rules[.] | has("ip_cidr"))
    )]) as $leg
  | if ($leg | length) > 0 then "legacy"
    else
      ([range(0; ($rules|length)) | select(
        $rules[.].type == "logical" and $rules[.].mode == "or"
        and ((($rules[.].rules // []) | map(.domain_suffix // []) | add // []) | index("rithmic.com")) != null
        and ((($rules[.].rules // []) | map(has("ip_cidr")) | any) == true)
      )]) as $rx
      | if ($rx | length) == 0 then "none"
        else
          ([range(0; ($rules|length)) | select(
            ($rules[.].action? != "sniff" and $rules[.].action? != "resolve" and $rules[.].action? != "hijack-dns")
            and (($rules[.].outbound // "") as $ob | ($ob != "" and (($dir | index($ob)) == null)))
          )][0]) as $fo
          | if ($fo != null) and ($rx[0] > $fo) then "after_other" else "ok" end
        end
    end'

pin_state() { # core file -> ok | legacy | after_other | none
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
      *)           pdesc="无" ;;
    esac
    printf '    配置 %-45s 单元 %-28s 钉死规则: %s\n' "$c" "$u" "$pdesc"
    if [ "$FMT" = full ] && [ "$c" != - ] && [ -f "$f" ]; then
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
