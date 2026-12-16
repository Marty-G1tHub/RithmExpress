#!/usr/bin/env bash
# RithmExpress 安装 / 卸载（任意 Ubuntu / Debian VPS；不依赖任何特定代理部署）
#
#   sudo ./install.sh                 # = --check：只读，显示当前值与计划改动、检测已装代理核心
#   sudo ./install.sh --apply         # 写入 sysctl 调优（BBR+fq、TCP 保活/缓冲），备份原值，安装到 /opt/rithmexpress
#   sudo ./install.sh --uninstall     # 删除调优文件，恢复安装前的值，删除 /opt/rithmexpress 与命令链接（备份保留）
#   sudo ./install.sh --status        # 已安装？当前生效值
#
# 选项（--apply）：
#   --no-bbr                不改拥塞控制 / 队列（保留系统现状）
#   --keepalive T,I,P       TCP keepalive 空闲/间隔/次数（默认 120,30,5）
#   --buf-mb N              TCP/套接字缓冲上限 MB（默认 16）
#   --no-kit                不复制到 /opt/rithmexpress、不建 /usr/local/bin/rithmexpress 命令
#
# 本脚本不改任何代理核心配置；服务端钉死请用 tools/pin-cores.sh（单独、可回滚），客户端规则用 tools/gen-client-rules.sh。
# 备份：/var/backups/rithmexpress/<时间戳>/；安装前原值：/var/lib/rithmexpress/orig.env（卸载时据此恢复）。
set -euo pipefail
# shellcheck source=lib/common.sh
. "$(dirname "$(readlink -f "$0")")/lib/common.sh"

MODE=check; BBR=1; KA="120,30,5"; BUF_MB=16; KIT=1
while [ $# -gt 0 ]; do
  case "$1" in
    --check) MODE=check ;; --apply) MODE=apply ;; --uninstall|--remove) MODE=uninstall ;; --status) MODE=status ;;
    --no-bbr) BBR=0 ;; --keepalive) KA="${2:?}"; shift ;; --buf-mb) BUF_MB="${2:?}"; shift ;; --no-kit) KIT=0 ;;
    -h|--help) print_help "$0"; exit 0 ;;
    *) die "未知参数: $1（--help 查看用法）" ;;
  esac; shift
done
IFS=, read -r KA_TIME KA_INTVL KA_PROBES <<<"$KA"
for v in "$KA_TIME" "$KA_INTVL" "$KA_PROBES" "$BUF_MB"; do [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -gt 0 ] || die "数值参数无效: $v"; done
[ "$BUF_MB" -le 256 ] || die "--buf-mb 过大（<=256）"

# 本工具管理的全部键（卸载按此恢复）
RX_KEYS="net.core.default_qdisc net.ipv4.tcp_congestion_control net.ipv4.tcp_slow_start_after_idle net.ipv4.tcp_mtu_probing net.ipv4.tcp_keepalive_time net.ipv4.tcp_keepalive_intvl net.ipv4.tcp_keepalive_probes net.ipv4.tcp_notsent_lowat net.ipv4.tcp_rmem net.ipv4.tcp_wmem net.core.rmem_max net.core.wmem_max"
# 内核默认值（找不到原值记录时的兜底）
kernel_default() {
  case "$1" in
    net.core.default_qdisc) echo pfifo_fast ;; net.ipv4.tcp_congestion_control) echo cubic ;;
    net.ipv4.tcp_slow_start_after_idle) echo 1 ;; net.ipv4.tcp_mtu_probing) echo 0 ;;
    net.ipv4.tcp_keepalive_time) echo 7200 ;; net.ipv4.tcp_keepalive_intvl) echo 75 ;; net.ipv4.tcp_keepalive_probes) echo 9 ;;
    net.ipv4.tcp_notsent_lowat) echo 4294967295 ;;
    net.ipv4.tcp_rmem) echo "4096 131072 6291456" ;; net.ipv4.tcp_wmem) echo "4096 16384 4194304" ;;
    net.core.rmem_max|net.core.wmem_max) echo 212992 ;;
  esac
}

render_conf() { # -> stdout
  local bb="" bytes=$((BUF_MB*1024*1024))
  if [ "$BBR" = 1 ]; then
    if bbr_available; then bb=$'# BBR 拥塞控制 + fq 队列（长距离链路下吞吐与排队延迟更稳）\nnet.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr'
    else bb="# 内核不支持 BBR：保留现有拥塞控制"; fi
  else bb="# --no-bbr：保留现有拥塞控制与队列"; fi
  local c; c=$(cat "$RX_HOME/templates/sysctl-rithmexpress.conf.tpl")
  c=${c//@@BBR_BLOCK@@/$bb}; c=${c//@@KA_TIME@@/$KA_TIME}; c=${c//@@KA_INTVL@@/$KA_INTVL}; c=${c//@@KA_PROBES@@/$KA_PROBES}
  c=${c//@@BUF_MB@@/$BUF_MB}; c=${c//@@BUF_BYTES@@/$bytes}
  printf '%s\n' "$c"
}
planned() { render_conf | sed -e 's/#.*//' | grep '=' ; }

conflicts() { # 其他 sysctl 文件里设置了同名键的（只提示）
  local f k
  for f in "$RX_ROOT"/etc/sysctl.conf "$RX_ROOT"/etc/sysctl.d/*.conf "$RX_ROOT"/usr/lib/sysctl.d/*.conf "$RX_ROOT"/run/sysctl.d/*.conf; do
    [ -f "$f" ] && [ "$f" != "$RX_SYSCTL_CONF" ] || continue
    for k in $RX_KEYS; do grep -qE "^[[:space:]]*${k//./\\.}[[:space:]]*=" "$f" && echo "  $f 也设置了 $k"; done
  done
  return 0
}

actual_qdisc() { # -> "网卡 实际队列"（真实系统只读；sysctl 默认值不等于已启动网卡的实际 qdisc）
  fake_mode && return 0
  have ip && have tc || return 0
  local dev q
  dev=$(ip -4 route show default 2>/dev/null | head -1 | rx_route_dev)
  [ -n "$dev" ] || return 0
  q=$(tc qdisc show dev "$dev" 2>/dev/null | rx_qdisc_name)
  [ -n "$q" ] && echo "$dev $q"
  return 0
}
show_table() {
  printf '  %-40s %-28s %s\n' "键" "当前" "计划"
  local k v cur
  while IFS='=' read -r k v; do
    cur=$(sc_get "$k" 2>/dev/null || echo "(无此键)")
    aq=""; [ "$k" = net.core.default_qdisc ] && aq=$(actual_qdisc)
    printf '  %-40s %-28s %s%s%s\n' "$k" "$cur" "$v" "$([ "$cur" = "$v" ] && echo "  ✓")" \
      "$([ -n "$aq" ] && echo "  （网卡 ${aq% *} 实际队列: ${aq#* }，与计划不同需重启或 tc 手动切换）")"
  done < <(planned)
}

do_check() {
  hdr "RithmExpress $RX_VERSION 检查（只读）"
  [ -r "$RX_ROOT/etc/os-release" ] && log "系统: $(. "$RX_ROOT/etc/os-release"; echo "${PRETTY_NAME:-?}")"
  log "内核: $(uname -r)；可用拥塞控制: $(sc_get net.ipv4.tcp_available_congestion_control 2>/dev/null || echo '?')"
  if [ -f "$RX_SYSCTL_CONF" ]; then log "已安装（$RX_SYSCTL_CONF）"; else log "未安装"; fi
  hdr "sysctl 当前值 vs 计划"; show_table
  local c; c=$(conflicts); [ -z "$c" ] || { warn "以下文件设置了同名键（本工具文件排最后，会覆盖它们；卸载后它们重新生效）:"; echo "$c"; }
  hdr "代理核心（只读检测）"; "$RX_HOME/tools/detect-cores.sh" --brief || true
  echo; log "下一步：sudo ./install.sh --apply   （回滚：sudo ./install.sh --uninstall）"
}

do_apply() {
  need_root
  local b k v
  b=$(backup_dir); log "备份目录: $b"
  mkdir -p "$RX_STATE_DIR" "$(dirname "$RX_SYSCTL_CONF")"; chmod 700 "$RX_STATE_DIR"
  for k in $RX_KEYS; do v=$(sc_get "$k" 2>/dev/null) && printf '%s=%s\n' "$k" "$v"; done >"$b/sysctl-before.env"
  [ -f "$RX_SYSCTL_CONF" ] && cp -a "$RX_SYSCTL_CONF" "$b/"
  if [ ! -f "$RX_STATE_DIR/orig.env" ]; then
    cp "$b/sysctl-before.env" "$RX_STATE_DIR/orig.env"; log "已记录安装前原值 → $RX_STATE_DIR/orig.env"
  else log "保留首次安装时记录的原值（重复 --apply 不覆盖）"; fi
  render_conf >"$RX_SYSCTL_CONF.tmp" && chmod 644 "$RX_SYSCTL_CONF.tmp" && mv "$RX_SYSCTL_CONF.tmp" "$RX_SYSCTL_CONF"
  log "写入 $RX_SYSCTL_CONF"
  if [ "$BBR" = 1 ] && grep -q '^net.ipv4.tcp_congestion_control=bbr' "$RX_SYSCTL_CONF"; then
    mkdir -p "$(dirname "$RX_MODLOAD_CONF")"; printf 'tcp_bbr\nsch_fq\n' >"$RX_MODLOAD_CONF"; log "开机加载 tcp_bbr / sch_fq → $RX_MODLOAD_CONF"
  else rm -f "$RX_MODLOAD_CONF"; fi
  sc_load_file "$RX_SYSCTL_CONF"; log "已生效（无需重启任何服务；已有连接的拥塞控制不变，新连接生效）"
  printf 'VERSION=%s\nBBR=%s\nKEEPALIVE=%s\nBUF_MB=%s\nINSTALLED=%s\nBACKUP=%s\n' "$RX_VERSION" "$BBR" "$KA" "$BUF_MB" "$(date -Is)" "$b" >"$RX_STATE_DIR/install.env"
  if [ "$KIT" = 1 ]; then
    if [ "$(readlink -f "$RX_HOME")" != "$(readlink -f "$RX_OPT_DIR" 2>/dev/null || echo -)" ]; then
      [ -d "$RX_OPT_DIR" ] && tar -C "$(dirname "$RX_OPT_DIR")" -czf "$b/opt-rithmexpress.tgz" "$(basename "$RX_OPT_DIR")"
      rm -rf "$RX_OPT_DIR.new"; mkdir -p "$RX_OPT_DIR.new"
      (cd "$RX_HOME" && tar --exclude=.git --exclude=out --exclude=logs --exclude=.scan-extra -cf - .) | tar -C "$RX_OPT_DIR.new" -xf -
      rm -rf "$RX_OPT_DIR"; mv "$RX_OPT_DIR.new" "$RX_OPT_DIR"
    fi
    mkdir -p "$(dirname "$RX_BIN_LINK")"; ln -sfn "$RX_OPT_DIR/rithmexpress" "$RX_BIN_LINK"
    log "工具包 → $RX_OPT_DIR；命令: rithmexpress（rithmexpress help）"
  fi
  hdr "生效结果"; show_table
}

do_uninstall() {
  need_root
  local b k v orig conf_bak="" cur setv
  b=$(backup_dir); log "备份目录: $b"
  if [ -f "$RX_SYSCTL_CONF" ]; then
    mv "$RX_SYSCTL_CONF" "$b/" && conf_bak="$b/$(basename "$RX_SYSCTL_CONF")"
    log "已移除 $RX_SYSCTL_CONF（备份在 $b）"
  fi
  [ -f "$RX_MODLOAD_CONF" ] && mv "$RX_MODLOAD_CONF" "$b/"
  orig="$RX_STATE_DIR/orig.env"
  for k in $RX_KEYS; do
    v=$( [ -f "$orig" ] && grep -m1 "^$k=" "$orig" | cut -d= -f2- ) || true
    if [ -z "$v" ]; then
      # 有原值记录但缺少该键（安装时内核不支持），跳过
      [ -f "$orig" ] && continue
      # 没有原值记录：只有当前值仍是本工具配置所设值时，才回到内核默认，避免覆盖用户手工改动
      cur=$(sc_get "$k" 2>/dev/null) || continue
      if [ -n "$conf_bak" ]; then
        setv=$(sed 's/#.*//' "$conf_bak" | awk -v key="$k" '
          /=/ {
            p = index($0, "=")
            kk = substr($0, 1, p - 1); gsub(/[[:space:]]/, "", kk)
            if (kk == key) {
              vv = substr($0, p + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", vv)
              print vv; exit
            }
          }')
      else
        setv=""
      fi
      [ -n "$setv" ] && [ "$cur" = "$setv" ] || continue
      v=$(kernel_default "$k")
    fi
    sc_has "$k" && sc_set "$k" "$v"
  done
  log "已恢复安装前的 sysctl 值$([ -f "$orig" ] || echo '（无原值记录，仅将仍匹配本工具设定的键回到内核默认）')"
  if ! fake_mode && have sysctl; then sysctl --system >/dev/null 2>&1 || true; log "已重新加载其他 sysctl 配置（它们的设置优先）"; fi
  [ -d "$RX_STATE_DIR" ] && { cp -a "$RX_STATE_DIR" "$b/state"; rm -rf "$RX_STATE_DIR"; }
  if [ -L "$RX_BIN_LINK" ]; then rm -f "$RX_BIN_LINK"; fi
  if [ -d "$RX_OPT_DIR" ] && [ "$(readlink -f "$RX_HOME")" != "$(readlink -f "$RX_OPT_DIR")" ]; then
    tar -C "$(dirname "$RX_OPT_DIR")" -czf "$b/opt-rithmexpress.tgz" "$(basename "$RX_OPT_DIR")"; rm -rf "$RX_OPT_DIR"; log "已删除 $RX_OPT_DIR"
  elif [ -d "$RX_OPT_DIR" ]; then warn "正从 $RX_OPT_DIR 运行，目录保留；可手动 rm -rf $RX_OPT_DIR"; fi
  log "卸载完成。代理核心里的钉死规则（如有）请用 tools/pin-cores.sh --remove 单独移除。"
}

do_status() {
  if [ -f "$RX_STATE_DIR/install.env" ]; then log "已安装："; sed 's/^/  /' "$RX_STATE_DIR/install.env"; else log "未安装"; fi
  hdr "当前值"; show_table
}

case "$MODE" in check) do_check ;; apply) do_apply ;; uninstall) do_uninstall ;; status) do_status ;; esac
