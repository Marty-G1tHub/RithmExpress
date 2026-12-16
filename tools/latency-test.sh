#!/usr/bin/env bash
# 延迟测试：从本机到 Rithmic / ATAS 网关的 TCP 建连时间（优先单进程 python3 去 fork 噪底，无则回退 bash /dev/tcp）+ 可选 ICMP。
# 只做 TCP 握手后立即关闭，不发送任何协议数据；输出 min / avg / p95 / max / jitter。
#   tools/latency-test.sh                        # lists/probe-targets.txt 里的目标，每个 5 次（间隔 0.2s）
#   tools/latency-test.sh -n 10 --icmp           # 10 次，并附 ICMP（很多 Rithmic 主机不回 ICMP，属正常）
#   tools/latency-test.sh --region chi -n 20     # 仅测试标签以 chi 开头的目标（如 chi / nyc / asia / atas）
#   tools/latency-test.sh --target 38.65.210.66:64100 --target rprotocol.rithmic.com:63100
#   tools/latency-test.sh --interval 0.5 --csv > out/latency.csv
set -uo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
export LC_ALL=C  # 小数点恒为 .，防非 C locale 下 EPOCHREALTIME/awk 把耗时算错
N=5; TO=3; INTERVAL=0.2; ICMP=0; CSV=0; REGION=""; TG=(); TARGETS="$RX_HOME/lists/probe-targets.txt"
while [ $# -gt 0 ]; do
  case "$1" in
    -n) N="${2:?}"; shift ;;
    -t|--timeout) TO="${2:?}"; shift ;;
    --interval) INTERVAL="${2:?}"; shift ;;
    --region) REGION="${2:?}"; shift ;;
    --icmp) ICMP=1 ;;
    --csv) CSV=1 ;;
    --target) TG+=("${2:?}"); shift ;;
    --targets) TARGETS="${2:?}"; shift ;;
    -h|--help) print_help "$0"; exit 0 ;;
    *) die "未知参数: $1" ;;
  esac; shift
done
[[ "$N" =~ ^[0-9]+$ ]] && [ "$N" -ge 1 ] && [ "$N" -le 100 ] || die "-n 取 1..100"
[[ "$TO" =~ ^[0-9]+(\.[0-9]+)?$ ]] && awk -v v="$TO" 'BEGIN{exit !(v > 0 && v <= 60)}' || die "-t/--timeout 须在 (0, 60] 秒内"
[[ "$INTERVAL" =~ ^[0-9]+(\.[0-9]+)?$ ]] && awk -v v="$INTERVAL" 'BEGIN{exit !(v >= 0 && v <= 10)}' || die "--interval 须在 [0, 10] 秒内"

rows=()
if [ ${#TG[@]} -gt 0 ]; then
  for t in "${TG[@]}"; do
    [[ "$t" == *:* && -n "${t%:*}" ]] || die "--target 格式 host:port"
    valid_port "${t##*:}" || die "--target 端口须为 1..65535 整数: $t"
    rows+=("${t%:*} ${t%:*} ${t##*:}")
  done
else
  while read -r l h p; do
    [ -n "$REGION" ] && [[ "$l" != "$REGION"* ]] && continue
    valid_port "$p" || die "目标文件端口须为 1..65535 整数: $l $h $p"
    rows+=("$l $h $p")
  done < <(sed 's/#.*//' "$TARGETS" | awk 'NF>=3')
fi
[ ${#rows[@]} -gt 0 ] || die "没有匹配的探测目标${REGION:+（--region $REGION）}"

is_fakeip() { [[ "$1" =~ ^198\.1[89]\. ]]; }   # 本机 DNS 被透明代理 fake-ip 接管（198.18.0.0/15）

probe_tcp_py() { # ip port n timeout interval -> 每行一个成功建连耗时(ms)
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import socket, sys, time
ip, port, n, to, iv = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4]), float(sys.argv[5])
for i in range(n):
    t0 = time.perf_counter()
    try:
        s = socket.create_connection((ip, port), timeout=to)
        dt = (time.perf_counter() - t0) * 1000.0
        s.close()
        print(f"{dt:.2f}")
    except OSError:
        pass
    if i + 1 < n and iv > 0:
        time.sleep(iv)
PY
}

tcp_ms_bash() { # ip port timeout -> ms（失败输出空）
  local ip=$1 port=$2 to=$3
  if [ -n "${EPOCHREALTIME:-}" ]; then
    timeout "$to" bash -c '
      t0=$EPOCHREALTIME
      exec 3<>"/dev/tcp/$1/$2" || exit 1
      t1=$EPOCHREALTIME
      exec 3>&-
      LC_ALL=C awk -v a="$t0" -v b="$t1" "BEGIN{printf \"%.2f\", (b-a)*1000}"
    ' _ "$ip" "$port" 2>/dev/null
  else
    local s e
    s=$(date +%s%N)
    if timeout "$to" bash -c 'exec 3<>"/dev/tcp/$1/$2" && exec 3>&-' _ "$ip" "$port" 2>/dev/null; then
      e=$(date +%s%N); awk -v d=$((e-s)) 'BEGIN{printf "%.2f", d/1e6}'
    fi
  fi
}

probe_tcp_bash() { # ip port n timeout interval
  local ip=$1 port=$2 n=$3 to=$4 iv=$5 i v need_sleep=0
  awk -v v="$iv" 'BEGIN{exit !(v > 0)}' && need_sleep=1
  for ((i=1; i<=n; i++)); do
    v=$(tcp_ms_bash "$ip" "$port" "$to")
    [ -n "$v" ] && printf '%s\n' "$v"
    [ "$i" -lt "$n" ] && [ "$need_sleep" = 1 ] && sleep "$iv"
  done
}

ENGINE=bash
if [ "${RX_LATENCY_ENGINE:-auto}" != bash ] && have python3; then ENGINE=python3; fi

stats() { # stdin: ms per line -> "min avg p95 max jitter ok"
  LC_ALL=C awk '
    NF {
      v = $1 + 0
      a[++n] = v
      s += v
      if (n > 1) { d = v - prev; if (d < 0) d = -d; js += d }
      prev = v
    }
    END {
      if (n == 0) { print "- - - - - 0"; exit }
      for (i = 2; i <= n; i++) {
        x = a[i]; j = i - 1
        while (j >= 1 && a[j] > x) { a[j+1] = a[j]; j-- }
        a[j+1] = x
      }
      idx = int((95 * n + 99) / 100)
      if (idx < 1) idx = 1
      if (idx > n) idx = n
      jit = (n > 1) ? sprintf("%.1f", js / (n - 1)) : "-"
      printf "%.1f %.1f %.1f %.1f %s %d", a[1], s / n, a[idx], a[n], jit, n
    }'
}

if [ "$CSV" = 1 ]; then
  echo "label,host,ip,port,tcp_min_ms,tcp_avg_ms,tcp_max_ms,ok,tries,icmp_avg_ms,icmp_loss,tcp_p95_ms,tcp_jitter_ms"
else
  hdr "TCP 建连延迟（$N 次，超时 ${TO}s，间隔 ${INTERVAL}s，引擎: $ENGINE；含本机 DNS 解析首个 IPv4）"
  printf '  %-20s %-16s %-6s %7s %7s %7s %7s %7s %6s %s\n' "目标" "IPv4" "端口" "min" "avg" "p95" "max" "jitter" "成功" "$([ "$ICMP" = 1 ] && echo 'ICMP avg/丢包')"
fi
for r in "${rows[@]}"; do
  read -r l h p <<<"$r"
  ip=$h; ip2int "$h" >/dev/null 2>&1 || ip=$(getent ahostsv4 "$h" 2>/dev/null | awk 'NR==1{print $1}')
  is_fakeip "$ip" && warn "$h 解析为 fake-ip $ip（本机 DNS 被透明代理接管），结果反映的是本机代理而非网关"
  [ -n "$ip" ] || { [ "$CSV" = 1 ] && echo "$l,$h,,${p},,,,0,$N,,,," || printf '  %-20s %s\n' "$l" "解析失败"; continue; }
  if [ "$ENGINE" = python3 ]; then
    vals=$(probe_tcp_py "$ip" "$p" "$N" "$TO" "$INTERVAL")
  else
    vals=$(probe_tcp_bash "$ip" "$p" "$N" "$TO" "$INTERVAL")
  fi
  read -r mn av p95 mx jit ok <<<"$(printf '%s\n' "$vals" | stats)"
  ic=""; il=""
  if [ "$ICMP" = 1 ] && have ping; then
    wto=${TO%.*}; [ "${wto:-0}" -ge 1 ] || wto=1
    out=$(ping -4 -n -q -c "$N" -W "$wto" "$ip" 2>/dev/null || true)
    il=$(grep -oE '[0-9.]+% packet loss' <<<"$out" | cut -d% -f1); ic=$(grep -oE '= [0-9.]+/[0-9.]+' <<<"$out" | cut -d/ -f2)
  fi
  if [ "$CSV" = 1 ]; then
    echo "$l,$h,$ip,$p,$mn,$av,$mx,$ok,$N,$ic,$il,$p95,$jit"
  else
    printf '  %-20s %-16s %-6s %7s %7s %7s %7s %7s %6s %s\n' "$l" "$ip" "$p" "$mn" "$av" "$p95" "$mx" "$jit" "$ok/$N" "$([ "$ICMP" = 1 ] && echo "${ic:--}ms/${il:--}%")"
  fi
done
[ "$CSV" = 1 ] || echo "  说明：TCP 建连 ≈ 1 个 RTT；jitter 为相邻样本绝对差均值（ms）；行情体验 = 你到 VPS + VPS 到网关两段之和。很多 Rithmic 主机不回 ICMP。"
