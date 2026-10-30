#!/usr/bin/env bash
# 只读路由检查：解析 Rithmic / ATAS 主机名 → 是否落在 lists/rithmic-cidrs.txt → 本机出口（ip route get：走哪个网卡/网关，
# 有没有被 WARP / WireGuard 之类隧道接口吃掉）→ 可选逐跳 traceroute / mtr。不改任何东西。
#   tools/route-check.sh                      # 默认目标（lists/probe-targets.txt）
#   tools/route-check.sh --host rprotocol.rithmic.com --host 38.65.210.66
#   tools/route-check.sh --trace              # 另外跑 mtr（有则用）或 traceroute（TCP 模式，需 root）
#   tools/route-check.sh --hops 20 --trace
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
HOSTS=(); TRACE=0; HOPS=25; TARGETS="$RX_HOME/lists/probe-targets.txt"
while [ $# -gt 0 ]; do
  case "$1" in --host) HOSTS+=("${2:?}"); shift ;; --trace) TRACE=1 ;; --hops) HOPS="${2:?}"; shift ;; --targets) TARGETS="${2:?}"; shift ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; *) die "未知参数: $1" ;; esac; shift
done
declare -A PORT=()
if [ ${#HOSTS[@]} -eq 0 ]; then
  while read -r _l h p; do HOSTS+=("$h"); PORT[$h]=$p; done < <(sed 's/#.*//' "$TARGETS" | awk 'NF>=3')
fi
is_fakeip() { [[ "$1" =~ ^198\.1[89]\. ]]; }   # 本机 DNS 被透明代理 fake-ip 接管（198.18.0.0/15）
resolve() { # host -> IPv4 列表
  if ip2int "$1" >/dev/null 2>&1; then echo "$1"; return; fi
  getent ahostsv4 "$1" 2>/dev/null | awk '{print $1}' | awk '!s[$0]++'
}
in_domain_list() { local h=$1 d; while read -r d; do [[ "$h" == "$d" || "$h" == *".$d" ]] && { echo "$d"; return 0; }; done < <(domains); return 1; }

hdr "默认路由 / 接口"
ip -4 route show default 2>/dev/null | sed 's/^/  /'
tun=$(ip -o link show 2>/dev/null | awk -F': ' '{print $2}' | grep -iE '^(wg|warp|tun|utun|CloudflareWARP)' | tr '\n' ' ')
[ -n "$tun" ] && warn "检测到隧道接口: $tun——下面看 Rithmic 目标的出口是否走了它（应走物理网卡直出）"

hdr "目标解析与出口"
printf '  %-28s %-16s %-22s %s\n' "主机" "IPv4" "清单命中" "出口（ip route get）"
miss=0
for h in "${HOSTS[@]}"; do
  ips=$(resolve "$h")
  [ -n "$ips" ] || { printf '  %-28s %s\n' "$h" "解析失败"; miss=1; continue; }
  dm=""; ip2int "$h" >/dev/null 2>&1 || dm=$(in_domain_list "$h" || echo "")
  for ip in $ips; do
    is_fakeip "$ip" && warn "$h 解析为 fake-ip $ip（本机 DNS 被透明代理接管），出口结果不可信"
    hitc=$(ip_in_list "$ip" || true)
    rt=$(ip -4 route get "$ip" 2>/dev/null | head -1 | sed -E 's/ +uid [0-9]+//; s/ +cache.*//')
    tag="${hitc:-${dm:+域名:$dm}}"; [ -n "$tag" ] || { tag="未在清单"; miss=1; }
    printf '  %-28s %-16s %-22s %s\n' "$h" "$ip" "$tag" "${rt:-?}"
  done
done
[ $miss = 0 ] || warn "有目标不在 IP 清单内：域名规则仍会覆盖按域名连接的流量；若长期如此，核实后补进 lists/rithmic-cidrs.txt（见 lists/SOURCES.md）"

if [ $TRACE = 1 ]; then
  for h in "${HOSTS[@]}"; do
    ip=$(resolve "$h" | head -1); [ -n "$ip" ] || continue
    hdr "逐跳：$h ($ip)"
    if have mtr; then mtr -4 -n -r -w -c 5 -m "$HOPS" ${PORT[$h]:+-T -P "${PORT[$h]}"} "$ip" 2>&1 | sed 's/^/  /'
    elif have traceroute; then traceroute -4 -n -m "$HOPS" ${PORT[$h]:+-T -p "${PORT[$h]}"} "$ip" 2>&1 | sed 's/^/  /'
    elif have tracepath; then tracepath -4 -n -m "$HOPS" "$ip" 2>&1 | sed 's/^/  /'
    else warn "没有 mtr / traceroute / tracepath（apt install -y mtr-tiny）"; break; fi
  done
fi
exit 0
