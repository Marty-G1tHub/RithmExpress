#!/usr/bin/env bash
# 只读路由检查：解析 Rithmic / ATAS 主机名 → 是否落在 lists/rithmic-cidrs.txt → 本机出口（ip route get：走哪个网卡/网关，
# 有没有被 WARP / WireGuard 之类隧道接口吃掉）→ 可选逐跳 traceroute / mtr。不改任何东西。
#   tools/route-check.sh                      # 默认目标（lists/probe-targets.txt）
#   tools/route-check.sh --region chi         # 仅检查标签以 chi 开头的目标（如 chi / nyc / asia / atas）
#   tools/route-check.sh --host rprotocol.rithmic.com --host 38.65.210.66
#   tools/route-check.sh --trace              # 另外跑 mtr（有则用）或 traceroute（TCP 模式，需 root）
#   tools/route-check.sh --hops 20 --trace
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
HOSTS=(); TRACE=0; HOPS=25; REGION=""; TARGETS="$RX_HOME/lists/probe-targets.txt"
while [ $# -gt 0 ]; do
  case "$1" in
    --host) HOSTS+=("${2:?}"); shift ;;
    --region) REGION="${2:?}"; shift ;;
    --trace) TRACE=1 ;;
    --hops) HOPS="${2:?}"; shift ;;
    --targets) TARGETS="${2:?}"; shift ;;
    -h|--help) print_help "$0"; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac; shift
done
[[ "$HOPS" =~ ^[0-9]+$ ]] && [ "$HOPS" -ge 1 ] && [ "$HOPS" -le 64 ] || die "--hops 取 1..64"

declare -A PORT=()
if [ ${#HOSTS[@]} -eq 0 ]; then
  while read -r l h p; do
    [ -n "$REGION" ] && [[ "$l" != "$REGION"* ]] && continue
    HOSTS+=("$h"); PORT[$h]=$p
  done < <(sed 's/#.*//' "$TARGETS" | awk 'NF>=3')
fi
[ ${#HOSTS[@]} -gt 0 ] || die "没有匹配的检查目标${REGION:+（--region $REGION）}"

is_fakeip() { [[ "$1" =~ ^198\.1[89]\. ]]; }   # 本机 DNS 被透明代理 fake-ip 接管（198.18.0.0/15）
resolve() { # host -> IPv4 列表
  if ip2int "$1" >/dev/null 2>&1; then echo "$1"; return; fi
  getent ahostsv4 "$1" 2>/dev/null | awk '{print $1}' | awk '!s[$0]++'
}
has_aaaa() {
  ip2int "$1" >/dev/null 2>&1 && return 1
  getent ahostsv6 "$1" 2>/dev/null | grep -q .
}
in_domain_list() { local h=$1 d; while read -r d; do [[ "$h" == "$d" || "$h" == *".$d" ]] && { echo "$d"; return 0; }; done < <(domains); return 1; }

hdr "默认路由 / 接口"
ip -4 route show default 2>/dev/null | sed 's/^/  /'
v6def=$(ip -6 route show default 2>/dev/null | head -1 || true)
[ -n "$v6def" ] && log "检测到 IPv6 默认路由: $v6def（双栈 VPS 需留意代理直连出站的 IPv4 优先策略）"
tun_list=()
while read -r _line; do
  _name=$(awk -F': ' '{print $2}' <<<"$_line"); _name=${_name%@*}
  _flags=$(sed -nE 's/.*<([^>]*)>.*/\1/p' <<<"$_line")
  _ltype=$(grep -oE 'link/[^ ]+' <<<"$_line" | head -1)
  [ -n "$_name" ] && rx_is_tunnel_iface "$_name" "$_flags" "$_ltype" && tun_list+=("$_name")
done < <(ip -o link show 2>/dev/null)
[ ${#tun_list[@]} -gt 0 ] && warn "检测到隧道接口: ${tun_list[*]} ——下面看 Rithmic 目标的出口是否走了它（应走物理网卡直出）"
if have ip; then
  pr=$(ip -4 rule show 2>/dev/null | rx_policy_rules)
  if [ -n "$pr" ]; then
    warn "检测到非默认策略路由（fwmark/自定义表），仅看 route get 可能产生直连假象:"
    sed 's/^/  /' <<<"$pr"
  fi
fi

hdr "目标解析与出口"
printf '  %-28s %-16s %-22s %s\n' "主机" "IPv4" "清单命中" "出口（ip route get）"
miss=0; tun_hit=0
for h in "${HOSTS[@]}"; do
  ips=$(resolve "$h")
  [ -n "$ips" ] || { printf '  %-28s %s\n' "$h" "解析失败"; miss=1; continue; }
  dm=""; ip2int "$h" >/dev/null 2>&1 || dm=$(in_domain_list "$h" || echo "")
  v6note=""; [ -n "$v6def" ] && has_aaaa "$h" && v6note=" [含AAAA]"
  for ip in $ips; do
    is_fakeip "$ip" && warn "$h 解析为 fake-ip $ip（本机 DNS 被透明代理接管），出口结果不可信"
    hitc=$(ip_in_list "$ip" || true)
    rt=$(ip -4 route get "$ip" 2>/dev/null | head -1 | sed -E 's/ +uid [0-9]+//; s/ +cache.*//')
    tag="${hitc:-${dm:+域名:$dm}}"; [ -n "$tag" ] || { tag="未在清单"; miss=1; }
    dev=$(rx_route_dev "$rt"); mark=""
    if [ -n "$dev" ] && [ ${#tun_list[@]} -gt 0 ]; then
      for _t in "${tun_list[@]}"; do [ "$dev" = "$_t" ] && { mark=" [走隧道!]"; tun_hit=1; }; done
    fi
    printf '  %-28s %-16s %-22s %s%s%s\n' "$h" "$ip" "$tag" "${rt:-?}" "$mark" "$v6note"
  done
done
[ $tun_hit = 0 ] || warn "有目标出口走了隧道接口，钉死未生效或本机路由被隧道接管（查 pin-cores 规则顺序与策略路由）"
[ $miss = 0 ] || warn "有目标不在 IP 清单内：域名规则仍会覆盖按域名连接的流量；若长期如此，核实后补进 lists/rithmic-cidrs.txt（见 lists/SOURCES.md）"

if [ $TRACE = 1 ]; then
  for h in "${HOSTS[@]}"; do
    ip=$(resolve "$h" | head -1); [ -n "$ip" ] || continue
    hdr "逐跳：$h ($ip)"
    if have mtr; then
      topt=(); [ -n "${PORT[$h]:-}" ] && topt=(-T -P "${PORT[$h]}")
      mtr -4 -n -r -w -c 5 -m "$HOPS" "${topt[@]}" "$ip" 2>&1 | sed 's/^/  /'
    elif have traceroute; then
      topt=(); [ -n "${PORT[$h]:-}" ] && topt=(-T -p "${PORT[$h]}")
      traceroute -4 -n -m "$HOPS" "${topt[@]}" "$ip" 2>&1 | sed 's/^/  /'
    elif have tracepath; then
      tracepath -4 -n -m "$HOPS" "$ip" 2>&1 | sed 's/^/  /'
    else warn "没有 mtr / traceroute / tracepath（apt install -y mtr-tiny）"; break; fi
  done
fi
exit 0
