#!/usr/bin/env bash
# RithmExpress 公共函数。被各脚本 source；不单独执行。
# 测试/演练：RX_ROOT=<目录> 把所有系统路径（/etc、/proc/sys、/var、/opt、/usr/local/bin）重定向到该目录下，不碰真实系统。
# shellcheck disable=SC2034
RX_VERSION="1.0.0"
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
ip2int() { # a.b.c.d -> 整数；非法返回 1
  local IFS=. a b c d
  read -r a b c d <<<"$1"
  for x in "$a" "$b" "$c" "$d"; do [[ "$x" =~ ^[0-9]{1,3}$ ]] && [ "$x" -le 255 ] || return 1; done
  echo $(( (a<<24) | (b<<16) | (c<<8) | d ))
}
valid_cidr() { # 合法且为规范网络地址（主机位为 0）
  local net=${1%/*} len=${1#*/} n m
  [[ "$1" == */* ]] && [[ "$len" =~ ^[0-9]{1,2}$ ]] && [ "$len" -le 32 ] || return 1
  n=$(ip2int "$net") || return 1
  m=$(( len == 0 ? 0 : (0xFFFFFFFF << (32-len)) & 0xFFFFFFFF ))
  [ $(( n & m )) -eq "$n" ]
}
ip_in_cidr() { # ip cidr
  local i n len m
  i=$(ip2int "$1") || return 1; n=$(ip2int "${2%/*}") || return 1; len=${2#*/}
  m=$(( len == 0 ? 0 : (0xFFFFFFFF << (32-len)) & 0xFFFFFFFF ))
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
