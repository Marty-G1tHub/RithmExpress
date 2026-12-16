#!/usr/bin/env bash
# RithmExpress 公共函数。被各脚本 source；不单独执行。
# 测试/演练：RX_ROOT=<目录> 把所有系统路径（/etc、/proc/sys、/var、/opt、/usr/local/bin）重定向到该目录下，不碰真实系统。
# shellcheck disable=SC2034
RX_VERSION="1.1.0"
RX_HOME="${RX_HOME:-$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)}"
RX_ROOT="${RX_ROOT:-}"
RX_PROC="${RX_PROC:-$RX_ROOT/proc}"
RX_SYSCTL_CONF="$RX_ROOT/etc/sysctl.d/99-zz-rithmexpress.conf"
RX_MODLOAD_CONF="$RX_ROOT/etc/modules-load.d/rithmexpress.conf"
RX_STATE_DIR="$RX_ROOT/var/lib/rithmexpress"
RX_BACKUP_BASE="$RX_ROOT/var/backups/rithmexpress"
RX_OPT_DIR="$RX_ROOT/opt/rithmexpress"
RX_BIN_LINK="$RX_ROOT/usr/local/bin/rithmexpress"
RX_DOMAINS="${RX_DOMAINS:-$RX_HOME/lists/rithmic-domains.txt}"
RX_CIDRS="${RX_CIDRS:-$RX_HOME/lists/rithmic-cidrs.txt}"

if [ -t 1 ]; then C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_B=$'\033[1m'; C_0=$'\033[0m'; else C_R=""; C_G=""; C_Y=""; C_B=""; C_0=""; fi
log()  { printf '%s[rx]%s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%s[rx] 警告:%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()  { printf '%s[rx] 错误:%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
hdr()  { printf '\n%s== %s%s\n' "$C_B" "$*" "$C_0"; }
have() { command -v "$1" >/dev/null 2>&1; }

# 真实系统（未设 RX_ROOT）上的写操作需要 root
need_root() { [ -n "$RX_ROOT" ] || [ "$(id -u)" -eq 0 ] || die "需要 root（请用 sudo 运行）"; }
fake_mode() { [ -n "$RX_ROOT" ]; }

# 读清单：去注释、去空白、去重（保持顺序）
read_list() { # file
  [ -r "$1" ] || die "清单不存在: $1"
  sed -e 's/#.*//' -e 's/[[:space:]]//g' "$1" | awk 'NF && !seen[$0]++'
}
domains() { read_list "$RX_DOMAINS"; }
cidrs()   { read_list "$RX_CIDRS"; }

# ---------- IPv4 / CIDR ----------
ip2int() { # a.b.c.d -> 整数；非法返回 1（前导零按十进制，08/09 不触发八进制解析）
  local IFS=. a b c d
  read -r a b c d <<<"$1"
  for x in "$a" "$b" "$c" "$d"; do [[ "$x" =~ ^[0-9]{1,3}$ ]] && [ "$((10#$x))" -le 255 ] || return 1; done
  echo $(( (10#$a<<24) | (10#$b<<16) | (10#$c<<8) | 10#$d ))
}
valid_port() { [[ "${1:-}" =~ ^[0-9]{1,5}$ ]] && [ "$((10#$1))" -ge 1 ] && [ "$((10#$1))" -le 65535 ]; }
# 打印脚本顶部连续 # 注释块作为 --help（动态提取，不再硬编码行号防漂移）
print_help() { awk 'NR==1{next} /^#/{sub(/^# ?/,""); print; next} /^$/{print ""; next} {exit}' "$1"; }
valid_cidr() { # 合法且为规范网络地址（主机位为 0）
  local net=${1%/*} len=${1#*/} n m
  [[ "$1" == */* ]] && [[ "$len" =~ ^[0-9]{1,2}$ ]] && [ "$len" -le 32 ] || return 1
  n=$(ip2int "$net") || return 1
  m=$(( 10#$len == 0 ? 0 : (0xFFFFFFFF << (32-10#$len)) & 0xFFFFFFFF ))
  [ $(( n & m )) -eq "$n" ]
}
ip_in_cidr() { # ip cidr
  local i n len m
  i=$(ip2int "$1") || return 1; n=$(ip2int "${2%/*}") || return 1; len=${2#*/}
  m=$(( 10#$len == 0 ? 0 : (0xFFFFFFFF << (32-10#$len)) & 0xFFFFFFFF ))
  [ $(( i & m )) -eq $(( n & m )) ]
}
ip_in_list() { # ip -> 命中的 CIDR（stdout），否则返回 1
  local c
  while read -r c; do ip_in_cidr "$1" "$c" && { echo "$c"; return 0; }; done < <(cidrs)
  return 1
}

# ---------- sysctl（经 /proc/sys 读写；RX_ROOT 下写到假 /proc） ----------
sc_path() { echo "$RX_PROC/sys/${1//.//}"; }
sc_has()  { [ -e "$(sc_path "$1")" ]; }
sc_get()  { local p; p=$(sc_path "$1"); [ -r "$p" ] || return 1; tr -s '\t ' '  ' <"$p"; }
sc_set()  { # key value
  local p; p=$(sc_path "$1")
  [ -e "$p" ] || { warn "内核没有 $1（容器/老内核？），跳过"; return 0; }
  if fake_mode; then printf '%s\n' "$2" >"$p"; else sysctl -q -w "$1=$2" >/dev/null || warn "设置 $1 失败"; fi
}
# 解析 key=value 文件并逐项写入（与 sysctl -p 等价，但能跳过不存在的键）
sc_load_file() { # file
  local k v
  while IFS= read -r line; do
    line=${line%%#*}; [[ "$line" == *=* ]] || continue
    k=$(sed 's/[[:space:]]//g' <<<"${line%%=*}"); v=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' <<<"${line#*=}")
    [ -n "$k" ] && sc_set "$k" "$v"
  done <"$1"
}

bbr_available() {
  [ -n "${RX_FORCE_NO_BBR:-}" ] && return 1
  grep -qw bbr "$(sc_path net.ipv4.tcp_available_congestion_control)" 2>/dev/null && return 0
  fake_mode && return 1
  have modprobe && modprobe tcp_bbr 2>/dev/null && grep -qw bbr "$(sc_path net.ipv4.tcp_available_congestion_control)" 2>/dev/null
}

backup_dir() { # 创建并输出本次备份目录
  local d; d="$RX_BACKUP_BASE/$(date +%Y%m%d-%H%M%S)-$$"
  mkdir -p "$d" && chmod 700 "$RX_BACKUP_BASE" "$d" && echo "$d"
}

# ---------- systemd ExecStart 解析 ----------
# systemctl show -p ExecStart --value 的输出（drop-in 覆写时多行，先空后实）→ 最后一个非空 path= 记录
rx_execstart_pick() { grep -E 'path=[^ ;]+' | tail -1; }
rx_execstart_path() { sed -nE 's/.*path=([^ ;]+).*/\1/p' <<<"$1" | head -1; }
rx_execstart_argv() { sed -nE 's/.*argv\[\]=([^;]*).*/\1/p' <<<"$1" | head -1 | sed -E 's/[[:space:]]+$//'; }
# 按核心区分配置参数（sing-box 的 -D/--directory 是工作目录，不是配置）；整 token 精确匹配防后缀误抓
rx_cfg_from_argv() { # core argv-string -> 配置路径（无则空）
  local core=$1; shift
  local -a toks=(); read -ra toks <<<"$*"
  local i t v
  for ((i=0; i<${#toks[@]}; i++)); do
    t=${toks[i]}; v=""
    case "$t" in *=*) v=${t#*=}; t=${t%%=*} ;; esac
    case "$core:$t" in
      sing-box:-c|sing-box:--config|sing-box:-C|sing-box:--config-directory|\
      xray:-c|xray:-config|xray:--config|xray:-confdir|xray:--confdir|xray:-d|\
      hysteria2:-c|hysteria2:--config)
        if [ -n "$v" ]; then echo "$v"; else [ $((i+1)) -lt ${#toks[@]} ] && echo "${toks[i+1]}"; fi
        return 0 ;;
    esac
  done
  return 0
}
# 单元的 ExecStart 原始输出；RX_UNITS_FILE 为测试注入（unit<TAB>config[<TAB>execstart，\n 分隔多记录]）
rx_unit_execstart() { # unit
  local unit=$1 line
  if [ -n "${RX_UNITS_FILE:-}" ]; then
    [ -r "$RX_UNITS_FILE" ] || return 1
    line=$(awk -F'\t' -v u="$unit" '$1==u{print $3; exit}' "$RX_UNITS_FILE")
    [ -n "$line" ] || return 1
    sed 's/\\n/\n/g' <<<"$line"; return 0
  fi
  have systemctl && [ -z "$RX_ROOT" ] || return 1
  systemctl show -p ExecStart --value "$unit" 2>/dev/null
}

# ---------- 路由 / 接口识别 ----------
rx_is_tunnel_iface() { # name flags linktype
  case "$1" in
    wg*|warp*|tun*|utun*|tailscale*|sing*|mihomo*|clash*|cf*|meta*|zt*|nebula*|CloudflareWARP*) return 0 ;;
  esac
  [ "${3:-}" = "link/none" ] && [[ "${2:-}" == *POINTOPOINT* ]] && return 0
  return 1
}
rx_route_dev() { sed -nE 's/.* dev ([^ ]+).*/\1/p' <<<"$1" | head -1; }
# ip -4 rule show 输出 → 非默认策略路由行（过滤 0/32766/32767 与 lookup main/default/local）
rx_policy_rules() {
  awk '$1!="0:" && $1!="32766:" && $1!="32767:" && $0 !~ /lookup (main|default|local)( |$)/'
}
# tc qdisc show dev 输出 → root qdisc 名
rx_qdisc_name() {
  awk '$1=="qdisc"{ if (!first) first=$2; if (/ root /) { print $2; found=1; exit } }
       END{ if (!found && first) print first }'
}
