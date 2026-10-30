#!/usr/bin/env bash
# 只读检测本机代理核心：xray / sing-box / hysteria2 的二进制、版本、systemd 单元、配置文件路径，
# 以及配置里是否已有 RithmExpress 钉死规则、是否有 WARP/WireGuard 类出站（钉死规则必须排在它们前面）。
#   tools/detect-cores.sh            人类可读
#   tools/detect-cores.sh --brief    精简
#   tools/detect-cores.sh --tsv      机器可读：core<TAB>config<TAB>unit<TAB>pinned(0/1)
# 不假设任何特定部署的路径：先看 systemd ExecStart 的 -c/-config/--config/-C，再看常见默认路径。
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
    cfg=$(grep -oE 'argv\[\]=[^;]*' <<<"$ex" | sed 's/argv\[\]=//' | grep -oE '(-c|-config|--config|-C)[ =][^ ]+' | head -1 | sed -E 's/^(-c|-config|--config|-C)[ =]//')
    [ -n "$cfg" ] && [[ "$cfg" != /* ]] && cfg="$(systemctl show -p WorkingDirectory --value "$u" 2>/dev/null)/$cfg"
    printf '%s\t%s\n' "$u" "${cfg:--}"
  done < <(systemctl list-units --type=service --all --no-legend --plain 2>/dev/null | awk '{print $1}')
}
pinned() { # file -> 0/1
  local f=$1
  [ -d "$f" ] && { grep -rqs '"rithmic.com"\|domain:rithmic.com\|suffix:rithmic.com' "$f" && echo 1 || echo 0; return; }
  grep -qs '"rithmic.com"\|domain:rithmic.com\|suffix:rithmic.com' "$f" && echo 1 || echo 0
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
    u=${r%%$'\t'*}; c=${r#*$'\t'}; f="$RX_ROOT$c"; pin=0; [ "$c" != - ] && [ -e "$f" ] && pin=$(pinned "$f")
    if [ "$FMT" = tsv ]; then printf '%s\t%s\t%s\t%s\n' "$core" "$c" "$u" "$pin"; continue; fi
    printf '    配置 %-45s 单元 %-28s 钉死规则: %s\n' "$c" "$u" "$([ "$pin" = 1 ] && echo 已有 || echo 无)"
    [ "$FMT" = full ] && [ "$c" != - ] && [ -f "$f" ] && has_tunnel_out "$f" && echo "    提示：此配置含 WARP/WireGuard 类出站——钉死规则须排在把流量导向它的规则之前（pin-cores.sh 会插到最前）"
  done
  unset seen
done
[ $found = 1 ] || { [ "$FMT" = tsv ] || log "未检测到 xray / sing-box / hysteria2（只用 sysctl 调优与客户端规则也可以）"; }
exit 0
