#!/usr/bin/env bash
# 延迟测试：从本机到 Rithmic / ATAS 网关的 TCP 建连时间（不依赖额外工具，bash /dev/tcp）+ 可选 ICMP。
# 只做 TCP 握手后立即关闭，不发送任何协议数据。
#   tools/latency-test.sh                        # lists/probe-targets.txt 里的目标，每个 5 次
#   tools/latency-test.sh -n 10 --icmp           # 10 次，并附 ICMP（很多 Rithmic 主机不回 ICMP，属正常）
#   tools/latency-test.sh --target 38.65.210.66:64100 --target rprotocol.rithmic.com:63100
#   tools/latency-test.sh --csv > out/latency.csv
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
N=5; TO=3; ICMP=0; CSV=0; TG=(); TARGETS="$RX_HOME/lists/probe-targets.txt"
while [ $# -gt 0 ]; do
  case "$1" in -n) N="${2:?}"; shift ;; -t|--timeout) TO="${2:?}"; shift ;; --icmp) ICMP=1 ;; --csv) CSV=1 ;;
    --target) TG+=("${2:?}"); shift ;; --targets) TARGETS="${2:?}"; shift ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; *) die "未知参数: $1" ;; esac; shift
done
[[ "$N" =~ ^[0-9]+$ ]] && [ "$N" -ge 1 ] && [ "$N" -le 100 ] || die "-n 取 1..100"
rows=()
if [ ${#TG[@]} -gt 0 ]; then for t in "${TG[@]}"; do [[ "$t" == *:* ]] || die "--target 格式 host:port"; rows+=("${t%:*} ${t%:*} ${t##*:}"); done
else while read -r l h p; do rows+=("$l $h $p"); done < <(sed 's/#.*//' "$TARGETS" | awk 'NF>=3'); fi

is_fakeip() { [[ "$1" =~ ^198\.1[89]\. ]]; }   # 本机 DNS 被透明代理 fake-ip 接管（198.18.0.0/15）
tcp_ms() { # host port -> 毫秒（失败输出空）
  local s e
  s=$(date +%s%N)
  if timeout "$TO" bash -c 'exec 3<>"/dev/tcp/$1/$2" && exec 3>&-' _ "$1" "$2" 2>/dev/null; then
    e=$(date +%s%N); awk -v d=$((e-s)) 'BEGIN{printf "%.1f", d/1e6}'
  fi
}
stats() { awk 'NF{n++; s+=$1; if(min==""||$1<min)min=$1; if($1>max)max=$1} END{if(n) printf "%.1f %.1f %.1f %d", min, s/n, max, n; else print "- - - 0"}'; }

[ $CSV = 1 ] && echo "label,host,ip,port,tcp_min_ms,tcp_avg_ms,tcp_max_ms,ok,tries,icmp_avg_ms,icmp_loss" || {
  hdr "TCP 建连延迟（$N 次，超时 ${TO}s；含本机 DNS 解析后的首个 IPv4）"
  printf '  %-20s %-16s %-6s %8s %8s %8s %7s %s\n' "目标" "IPv4" "端口" "min" "avg" "max" "成功" "$([ $ICMP = 1 ] && echo 'ICMP avg/丢包')"; }
for r in "${rows[@]}"; do
  read -r l h p <<<"$r"
  ip=$h; ip2int "$h" >/dev/null 2>&1 || ip=$(getent ahostsv4 "$h" 2>/dev/null | awk 'NR==1{print $1}')
  is_fakeip "$ip" && warn "$h 解析为 fake-ip $ip（本机 DNS 被透明代理接管），结果反映的是本机代理而非网关"
  [ -n "$ip" ] || { [ $CSV = 1 ] && echo "$l,$h,,${p},,,,0,$N,," || printf '  %-20s %s\n' "$l" "解析失败"; continue; }
  vals=""; for _ in $(seq "$N"); do v=$(tcp_ms "$ip" "$p"); vals+="${v}"$'\n'; done
  read -r mn av mx ok <<<"$(printf '%s' "$vals" | stats)"
  ic=""; il=""
  if [ $ICMP = 1 ] && have ping; then
    out=$(ping -4 -n -q -c "$N" -W "$TO" "$ip" 2>/dev/null || true)
    il=$(grep -oE '[0-9.]+% packet loss' <<<"$out" | cut -d% -f1); ic=$(grep -oE '= [0-9.]+/[0-9.]+' <<<"$out" | cut -d/ -f2)
  fi
  if [ $CSV = 1 ]; then echo "$l,$h,$ip,$p,$mn,$av,$mx,$ok,$N,$ic,$il"
  else printf '  %-20s %-16s %-6s %8s %8s %8s %7s %s\n' "$l" "$ip" "$p" "$mn" "$av" "$mx" "$ok/$N" "$([ $ICMP = 1 ] && echo "${ic:--}ms/${il:--}%")"; fi
done
[ $CSV = 1 ] || echo "  说明：TCP 建连 ≈ 1 个 RTT；行情体验 = 你到 VPS + VPS 到网关两段之和。很多 Rithmic 主机不回 ICMP。"
