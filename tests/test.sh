#!/usr/bin/env bash
# RithmExpress 本地测试（不改真实系统：全部在 RX_ROOT 假根目录里进行）
# 需要: bash jq；可选: shellcheck mihomo sing-box xray python3（缺的 SKIP）
set -uo pipefail
cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." || exit 1
export PATH="$PATH:/usr/sbin:/sbin:$HOME/bin"
P=0; F=0; S=0
# 测试用 IP 运行时拼接，避免仓库里出现“像真实 IP”的字面量
ipj() { local IFS=.; echo "$*"; }
ok(){ P=$((P+1)); echo "  PASS  $*"; }; bad(){ F=$((F+1)); echo "  FAIL  $*"; }; skip(){ S=$((S+1)); echo "  SKIP  $*"; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
. lib/common.sh

echo "== 语法 / shellcheck"
SH=(install.sh uninstall.sh rithmexpress lib/common.sh tools/*.sh scripts/*.sh tests/test.sh .githooks/pre-commit .githooks/pre-push)
e=0; for f in "${SH[@]}"; do bash -n "$f" || { e=1; echo "    $f"; }; done; [ $e = 0 ] && ok "bash -n 全部通过" || bad "语法错误"
if have shellcheck; then shellcheck -S warning -e SC1090,SC1091,SC2015 "${SH[@]}" >"$T/sc" 2>&1 && ok "shellcheck (warning 级) 通过" || { bad "shellcheck"; head -40 "$T/sc"; }
else skip "shellcheck 未安装"; fi
e=0; for f in install.sh uninstall.sh rithmexpress tools/*.sh scripts/*.sh .githooks/*; do [ -x "$f" ] || { bad "不可执行: $f"; e=1; }; done; [ $e = 0 ] && ok "脚本均可执行"

echo "== 清单"
nd=$(domains | wc -l); nc=$(cidrs | wc -l)
[ "$nd" -ge 6 ] && [ "$nc" -ge 20 ] && ok "清单: $nd 域名 / $nc 网段" || bad "清单条目过少"
badc=$(cidrs | while read -r c; do valid_cidr "$c" || echo "$c"; done); [ -z "$badc" ] && ok "全部 CIDR 合法且为规范网络地址" || bad "非规范 CIDR: $badc"
bigc=$(cidrs | awk -F/ '$2<24'); [ -z "$bigc" ] && ok "无大于 /24 的运营商大段" || bad "存在大段: $bigc"
badd=$(domains | grep -vE '^[a-z0-9-]+(\.[a-z0-9-]+)+$' || true); [ -z "$badd" ] && ok "域名格式" || bad "域名格式: $badd"
[ "$(cidrs | sort | uniq -d)" = "" ] && [ "$(domains | sort | uniq -d)" = "" ] && ok "无重复" || bad "有重复"
miss=$(cidrs | while read -r c; do grep -qF "${c%/*}" lists/SOURCES.md || echo "$c"; done); [ -z "$miss" ] && ok "每个网段在 SOURCES.md 有来源行" || bad "SOURCES.md 缺: $miss"
ex_bad=0; for x in 104.153.226.0/27 64.125.103.224/27; do cidrs | grep -xF "$x" >/dev/null && { bad "排除项 $x 不应在清单"; ex_bad=1; }; done; [ $ex_bad = 0 ] && ok "排除项不在清单"
ip_in_cidr 38.65.210.66 38.65.210.64/28 && ! ip_in_cidr "$(ipj 38 65 210 80)" 38.65.210.64/28 && [ "$(ip_in_list 208.97.247.100)" = 208.97.247.96/28 ] && ! ip_in_list 203.0.113.9 >/dev/null && ok "CIDR 匹配函数" || bad "CIDR 匹配函数"
pt_bad=0
while read -r _l h p; do
  ip2int "$h" >/dev/null 2>&1 && { ip_in_list "$h" >/dev/null || { bad "探测目标 $h 不在清单"; pt_bad=1; }; }
  [[ "$p" =~ ^[0-9]+$ ]] || { bad "端口 $p"; pt_bad=1; }
done < <(sed 's/#.*//' lists/probe-targets.txt | awk 'NF>=3')
[ $pt_bad = 0 ] && ok "探测目标 IP 均在清单内"

echo "== 公共函数（前导零 / ExecStart 解析 / 隧道与策略路由识别）"
[ "$(ip2int "$(ipj 010 08 09 1)")" = 168298753 ] && ok "ip2int 前导零按十进制（08/09 不崩溃、010 不变 8）" || bad "ip2int 前导零"
valid_port 443 && valid_port 65535 && ! valid_port 0 && ! valid_port 65536 && ! valid_port abc && ! valid_port "" && ok "valid_port 边界" || bad "valid_port"
[ "$(rx_cfg_from_argv sing-box '/usr/bin/sing-box -D /var/lib/sing-box -C /etc/sing-box run')" = /etc/sing-box ] \
  && [ "$(rx_cfg_from_argv sing-box '/usr/bin/sing-box -D /var/lib/sing-box -c /etc/sing-box/config.json run')" = /etc/sing-box/config.json ] \
  && [ "$(rx_cfg_from_argv sing-box 'sing-box --directory=/var/lib/sing-box --config-directory=/etc/sing-box run')" = /etc/sing-box ] \
  && ok "sing-box: -D 工作目录不误抓，-C/-c/--config-directory 正确" || bad "sing-box ExecStart 解析"
[ "$(rx_cfg_from_argv xray '/usr/local/bin/xray run -d /usr/local/etc/xray')" = /usr/local/etc/xray ] \
  && [ "$(rx_cfg_from_argv xray 'xray -config=/etc/xray/config.json')" = /etc/xray/config.json ] \
  && [ "$(rx_cfg_from_argv hysteria2 'hysteria server -c /etc/hysteria/config.yaml')" = /etc/hysteria/config.yaml ] \
  && [ -z "$(rx_cfg_from_argv sing-box 'sing-box run --disable-color -D /var/lib/sing-box')" ] \
  && ok "xray -d/-config、hysteria2 -c 解析；无配置参数返回空" || bad "xray/hysteria2 ExecStart 解析"
rec=$(printf '{ path= ; argv[]= ; }\n{ path=/usr/bin/sing-box ; argv[]=/usr/bin/sing-box -c /etc/sing-box/config.json run ; }\n' | rx_execstart_pick)
[ "$(rx_execstart_path "$rec")" = /usr/bin/sing-box ] && ok "ExecStart drop-in 多记录取最后非空" || bad "ExecStart 多记录"
rx_is_tunnel_iface tailscale0 "POINTOPOINT,UP" link/none && rx_is_tunnel_iface meta0 "UP" link/none \
  && rx_is_tunnel_iface mihomo0 "UP" link/none && rx_is_tunnel_iface singtun "POINTOPOINT,UP" link/none \
  && rx_is_tunnel_iface custom0 "POINTOPOINT,UP" link/none \
  && ! rx_is_tunnel_iface eth0 "BROADCAST,MULTICAST,UP" link/ether \
  && ! rx_is_tunnel_iface ppp0 "POINTOPOINT,UP" link/ppp \
  && ok "隧道接口识别（tailscale/meta/mihomo/link-none，物理口不误报）" || bad "隧道接口识别"
[ "$(rx_route_dev '38.65.210.66 via 192.0.2.1 dev eth0 src 192.0.2.2 uid 0')" = eth0 ] && ok "route get 出口 dev 提取" || bad "rx_route_dev"
pr=$(printf '0:\tfrom all lookup local\n100:\tfrom all fwmark 0x1 lookup 100\n32766:\tfrom all lookup main\n32767:\tfrom all lookup default\n' | rx_policy_rules)
[ "$(wc -l <<<"$pr")" = 1 ] && grep -q fwmark <<<"$pr" && ok "策略路由过滤（只留非默认 fwmark/自定义表）" || bad "rx_policy_rules"
[ "$(printf 'qdisc fq_codel 0: root refcnt 2 limit 10240p\nqdisc fq 8001: parent :1\n' | rx_qdisc_name)" = fq_codel ] && ok "tc root qdisc 名提取" || bad "rx_qdisc_name"

echo "== install / uninstall 往返（假根目录）"
R="$T/root"; mkproc() {
  mkdir -p "$R/etc/sysctl.d"
  local k v; while IFS='=' read -r k v; do mkdir -p "$(dirname "$R/proc/sys/${k//.//}")"; printf '%s\n' "$v" >"$R/proc/sys/${k//.//}"; done <<'KV'
net.core.default_qdisc=fq_codel
net.ipv4.tcp_congestion_control=cubic
net.ipv4.tcp_available_congestion_control=reno cubic bbr
net.ipv4.tcp_slow_start_after_idle=1
net.ipv4.tcp_mtu_probing=0
net.ipv4.tcp_keepalive_time=7200
net.ipv4.tcp_keepalive_intvl=75
net.ipv4.tcp_keepalive_probes=9
net.ipv4.tcp_notsent_lowat=4294967295
net.ipv4.tcp_rmem=4096 131072 6291456
net.ipv4.tcp_wmem=4096 16384 4194304
net.core.rmem_max=212992
net.core.wmem_max=212992
KV
}
snap() { (cd "$R/proc/sys" && find . -type f | sort | while read -r f; do printf '%s=%s\n' "$f" "$(cat "$f")"; done); }
mkproc; echo "net.ipv4.tcp_keepalive_time=600" >"$R/etc/sysctl.d/50-other.conf"; before=$(snap)
export RX_ROOT="$R"
./install.sh --check >"$T/chk" 2>&1 && grep -q '计划' "$T/chk" && [ "$before" = "$(snap)" ] && [ ! -e "$R/etc/sysctl.d/99-zz-rithmexpress.conf" ] && ok "--check 只读（无任何改动）" || { bad "--check"; tail -5 "$T/chk"; }
grep -q '50-other.conf 也设置了 net.ipv4.tcp_keepalive_time' "$T/chk" && ok "--check 提示其他 sysctl 文件的同名键" || bad "冲突提示缺失"
./install.sh --apply >"$T/ap" 2>&1 && ok "--apply 运行" || { bad "--apply"; tail -5 "$T/ap"; }
c="$R/etc/sysctl.d/99-zz-rithmexpress.conf"
[ -f "$c" ] && grep -qx 'net.ipv4.tcp_congestion_control=bbr' "$c" && grep -qx 'net.core.default_qdisc=fq' "$c" && grep -qx 'net.ipv4.tcp_keepalive_time=120' "$c" && ok "配置文件含 BBR+fq、keepalive 120" || bad "配置文件内容"
! grep -q '@@' "$c" && ok "无残留占位符" || bad "残留占位符"
[ "$(cat "$R/proc/sys/net/ipv4/tcp_congestion_control")" = bbr ] && [ "$(cat "$R/proc/sys/net/ipv4/tcp_slow_start_after_idle")" = 0 ] && [ "$(cat "$R/proc/sys/net/core/rmem_max")" = 16777216 ] && ok "值已生效（bbr / slow_start 0 / rmem_max 16MB）" || bad "值未生效"
grep -qx tcp_bbr "$R/etc/modules-load.d/rithmexpress.conf" && grep -qx sch_fq "$R/etc/modules-load.d/rithmexpress.conf" && ok "modules-load tcp_bbr + sch_fq" || bad "modules-load"
[ -f "$R/var/lib/rithmexpress/orig.env" ] && grep -qx 'net.ipv4.tcp_congestion_control=cubic' "$R/var/lib/rithmexpress/orig.env" && ok "记录安装前原值" || bad "原值记录"
ls "$R"/var/backups/rithmexpress/*/sysctl-before.env >/dev/null 2>&1 && [ "$(stat -c %a "$R/var/backups/rithmexpress")" = 700 ] && ok "备份目录（700）" || bad "备份目录"
[ -x "$R/opt/rithmexpress/install.sh" ] && [ -L "$R/usr/local/bin/rithmexpress" ] && [ ! -e "$R/opt/rithmexpress/.git" ] && ok "工具包安装到 /opt/rithmexpress + 命令链接" || bad "工具包安装"
RX_HOME="$R/opt/rithmexpress" "$R/opt/rithmexpress/rithmexpress" version | grep RithmExpress >/dev/null && ok "已安装命令可运行" || bad "已安装命令"
./install.sh --apply --keepalive 60,10,6 >"$T/ap2" 2>&1 && grep -qx 'net.ipv4.tcp_keepalive_time=60' "$c" && grep -qx 'net.ipv4.tcp_congestion_control=cubic' "$R/var/lib/rithmexpress/orig.env" && ok "重复 --apply 幂等更新，保留首次原值" || bad "重复 apply"
./install.sh --status >/dev/null 2>&1 && ok "--status" || bad "--status"
./uninstall.sh >"$T/un" 2>&1 && ok "uninstall 运行" || { bad "uninstall"; tail -5 "$T/un"; }
[ "$before" = "$(snap)" ] && ok "卸载后 sysctl 值与安装前完全一致" || { bad "卸载后值不一致"; diff <(echo "$before") <(snap); }
[ ! -e "$c" ] && [ ! -e "$R/etc/modules-load.d/rithmexpress.conf" ] && [ ! -e "$R/opt/rithmexpress" ] && [ ! -e "$R/usr/local/bin/rithmexpress" ] && [ ! -e "$R/var/lib/rithmexpress" ] && [ -f "$R/etc/sysctl.d/50-other.conf" ] && ok "卸载清理干净（他人文件保留）" || bad "卸载残留"
ls "$R"/var/backups/rithmexpress/*/99-zz-rithmexpress.conf >/dev/null 2>&1 && ok "卸载前配置已备份" || bad "卸载备份"
# 无 orig.env 兜底：保留手工修改过的键，仅恢复仍等于本工具设定值的键
rm -rf "$R"; mkproc; ./install.sh --apply --no-kit >/dev/null 2>&1
rm -f "$R/var/lib/rithmexpress/orig.env"
printf '300\n' >"$R/proc/sys/net/ipv4/tcp_keepalive_time"
./install.sh --uninstall >/dev/null 2>&1
[ "$(cat "$R/proc/sys/net/ipv4/tcp_keepalive_time")" = 300 ] && [ "$(cat "$R/proc/sys/net/ipv4/tcp_slow_start_after_idle")" = 1 ] && ok "无 orig.env 卸载：保留手工修改值，恢复本工具设定值" || bad "无 orig.env 兜底恢复逻辑"
rm -rf "$R"; mkproc; printf 'reno cubic\n' >"$R/proc/sys/net/ipv4/tcp_available_congestion_control"; before=$(snap)
./install.sh --apply --no-kit >/dev/null 2>&1; ! grep -q '^net.ipv4.tcp_congestion_control' "$R/etc/sysctl.d/99-zz-rithmexpress.conf" && [ "$(cat "$R/proc/sys/net/ipv4/tcp_congestion_control")" = cubic ] && [ ! -e "$R/opt/rithmexpress" ] && ok "无 BBR 内核：不改拥塞控制；--no-kit 不装工具包" || bad "无 BBR / --no-kit"
./install.sh --uninstall >/dev/null 2>&1; [ "$before" = "$(snap)" ] && ok "无 BBR 往返一致" || bad "无 BBR 往返"
rm -rf "$R"; mkproc; before=$(snap); ./install.sh --apply --no-bbr --no-kit >/dev/null 2>&1; [ "$(cat "$R/proc/sys/net/core/default_qdisc")" = fq_codel ] && ./install.sh --uninstall >/dev/null 2>&1 && [ "$before" = "$(snap)" ] && ok "--no-bbr 保留队列/拥塞控制，往返一致" || bad "--no-bbr"
rm -f "$R/proc/sys/net/ipv4/tcp_notsent_lowat"; ./install.sh --apply --no-kit >"$T/ap3" 2>&1 && grep -q '没有 net.ipv4.tcp_notsent_lowat' "$T/ap3" && ok "缺失的内核键：警告并跳过（容器 / 老内核）" || bad "缺失键处理"
./install.sh --uninstall >/dev/null 2>&1
./install.sh --apply --keepalive 0,1,1 >/dev/null 2>&1 && bad "非法参数应失败" || ok "非法 --keepalive 被拒绝"
./install.sh --bogus >/dev/null 2>&1 && bad "未知参数应失败" || ok "未知参数被拒绝"
unset RX_ROOT

echo "== detect-cores / pin-cores（假根目录）"
R="$T/pin"; mkdir -p "$R/usr/local/etc/xray" "$R/etc/sing-box" "$R/etc/hysteria"
cp tests/fixtures/xray.json "$R/usr/local/etc/xray/config.json"; cp tests/fixtures/sing-box.json "$R/etc/sing-box/config.json"; printf 'listen: :443\nacl:\n  inline:\n    - reject(geoip:cn)\n' >"$R/etc/hysteria/config.yaml"
export RX_ROOT="$R"
out=$(tools/detect-cores.sh --tsv); [ "$(wc -l <<<"$out")" = 3 ] && grep -q $'^xray\t/usr/local/etc/xray/config.json\t-\t0$' <<<"$out" && grep -q $'^hysteria2\t/etc/hysteria/config.yaml' <<<"$out" && ok "detect-cores: 三种核心按默认路径识别" || { bad "detect-cores"; echo "$out"; }
dfull=$(tools/detect-cores.sh); grep -q 'connIdle=300s' <<<"$dfull" && ok "detect-cores: 审计提示 Xray 默认 connIdle" || bad "detect-cores connIdle 提示缺失"
printf 'xray@edge.service\t/srv/custom/xr.json\n' >"$T/units"; mkdir -p "$R/srv/custom"; cp tests/fixtures/xray.json "$R/srv/custom/xr.json"
du=$(RX_UNITS_FILE="$T/units" tools/detect-cores.sh --tsv); grep -q $'^xray\t/srv/custom/xr.json\txray@edge.service\t0$' <<<"$du" && ok "detect-cores: systemd 单元里的自定义配置路径" || { bad "detect-cores 单元解析"; RX_UNITS_FILE="$T/units" tools/detect-cores.sh --tsv; }
printf 'sing-box.service\t-\t{ path= ; argv[]= ; }\\n{ path=/usr/bin/sing-box ; argv[]=/usr/bin/sing-box -D /var/lib/sing-box -c /etc/sing-box/config.json run ; }\n' >"$T/units-sb"
dsb=$(RX_UNITS_FILE="$T/units-sb" tools/detect-cores.sh --tsv)
grep -q $'^sing-box\t/etc/sing-box/config.json\tsing-box.service\t0$' <<<"$dsb" && ok "detect-cores: 官方 sing-box 单元 -D 不误抓、多记录取最后" || { bad "detect-cores sing-box 单元解析"; echo "$dsb"; }
x0=$(jq -S . "$R/usr/local/etc/xray/config.json"); s0=$(jq -S . "$R/etc/sing-box/config.json")
tools/pin-cores.sh --check >"$T/pc" 2>&1; [ "$x0" = "$(jq -S . "$R/usr/local/etc/xray/config.json")" ] && grep -q '将在规则最前插入' "$T/pc" && grep -q 'hysteria2' "$T/pc" && ok "pin --check 只读并给出计划" || { bad "pin --check"; cat "$T/pc"; }
tools/pin-cores.sh --apply >"$T/pa" 2>&1 && ok "pin --apply 运行" || { bad "pin --apply"; cat "$T/pa"; }
X="$R/usr/local/etc/xray/config.json"; SB="$R/etc/sing-box/config.json"
jq -e --argjson n "$(cidrs | wc -l)" '.routing.rules[0].ruleTag=="rithmexpress-domain" and (.routing.rules[0].domain|index("domain:rithmic.com"))!=null and .routing.rules[1].ruleTag=="rithmexpress-ip" and (.routing.rules[1].ip|length)==$n and .routing.rules[0].outboundTag=="direct" and .routing.rules[2].outboundTag=="warp"' "$X" >/dev/null && ok "xray: 钉死规则插在最前（WARP 规则之前），出站 direct" || bad "xray 规则位置/内容"
jq -e --argjson n "$(cidrs | wc -l)" '.route.rules[0].type=="logical" and .route.rules[0].mode=="or" and .route.rules[0].outbound=="direct" and (.route.rules[0].rules[0].domain_suffix|index("atas.net"))!=null and (.route.rules[0].rules[1].ip_cidr|length)==$n and .route.rules[1].outbound=="via-upstream"' "$SB" >/dev/null && ok "sing-box: logical/or 钉死规则插在最前，独立匹配域名与纯 IP" || bad "sing-box logical/or 规则"
if have xray; then xray run -test -config "$X" >/dev/null 2>&1 && ok "xray -test 通过（钉死后）" || bad "xray -test"; else skip "xray 未安装"; fi
if have sing-box; then sing-box check -c "$SB" >/dev/null 2>&1 && ok "sing-box check 通过（钉死后）" || bad "sing-box check"; else skip "sing-box 未安装"; fi
x1=$(cat "$X"); tools/pin-cores.sh --apply >"$T/pa2" 2>&1; [ "$x1" = "$(cat "$X")" ] && grep -q '无改动' "$T/pa2" && ok "重复 --apply 幂等" || bad "pin 不幂等"
[ "$(tools/detect-cores.sh --tsv | awk -F'\t' '$1!="hysteria2"{s+=$4} END{print s}')" = 2 ] && ok "detect-cores 识别已钉死" || bad "detect 钉死状态"
tools/detect-cores.sh | grep -q 'UseIPv4' && ok "detect-cores: 提示钉死出站未设 UseIPv4" || bad "detect UseIPv4 提示缺失"
ls "$R"/var/backups/rithmexpress/*/usr_local_etc_xray_config.json >/dev/null 2>&1 && ok "修改前已备份" || bad "pin 备份"
tools/pin-cores.sh --remove >/dev/null 2>&1; [ "$x0" = "$(jq -S . "$X")" ] && [ "$s0" = "$(jq -S . "$SB")" ] && ok "pin --remove 后与原配置语义一致" || bad "pin --remove 往返"
# sing-box 含前置 sniff / hijack-dns 时，插入在其后且在分流规则之前
SB_PRE="$R/sb-pre.json"
jq '.route.rules = [{action:"sniff"},{protocol:"dns",action:"hijack-dns"}] + .route.rules' tests/fixtures/sing-box.json >"$SB_PRE"
sbp0=$(jq -S . "$SB_PRE")
tools/pin-cores.sh --apply --core sing-box --config "$SB_PRE" >/dev/null 2>&1 \
  && jq -e '.route.rules[0].action=="sniff" and .route.rules[1].action=="hijack-dns" and .route.rules[2].type=="logical" and .route.rules[2].mode=="or" and .route.rules[3].outbound=="via-upstream"' "$SB_PRE" >/dev/null \
  && ok "sing-box: 插在 sniff / hijack-dns 之后、分流规则之前" || bad "sing-box sniff 顺序"
tools/pin-cores.sh --remove --core sing-box --config "$SB_PRE" >/dev/null 2>&1 && [ "$sbp0" = "$(jq -S . "$SB_PRE")" ] && ok "sing-box: 含 sniff 配置 --remove 往返一致" || bad "sing-box sniff 移除往返"
# sing-box v1.0.0 旧版合并字段（AND）规则：detect 告警 + pin --apply 自动升级为 logical/or
SB_LEG="$R/etc/sing-box/config.json"
jq '.route.rules = [{domain_suffix:["rithmic.com"],ip_cidr:["38.65.210.64/28"],outbound:"direct"}] + .route.rules' tests/fixtures/sing-box.json >"$SB_LEG"
tools/detect-cores.sh | grep -q '旧版 AND 规则' && ok "detect-cores: 识别 sing-box 旧版 AND 规则" || bad "detect-cores 旧版规则告警"
tools/pin-cores.sh --apply --core sing-box --config "$SB_LEG" >/dev/null 2>&1 \
  && jq -e '[.route.rules[] | select(.domain_suffix? != null and has("ip_cidr"))] | length == 0' "$SB_LEG" >/dev/null \
  && jq -e '.route.rules[0].type=="logical" and .route.rules[0].mode=="or"' "$SB_LEG" >/dev/null \
  && ok "pin-cores: 旧版 sing-box AND 规则自动升级为 logical/or" || bad "sing-box 旧版规则升级"
N="$R/nf.json"; cp tests/fixtures/xray-nofreedom.json "$N"; n0=$(jq -S . "$N")
tools/pin-cores.sh --apply --core xray --config "$N" >/dev/null 2>&1 && jq -e '(.outbounds[] | select(.tag=="rx-direct") | .settings.domainStrategy)=="UseIPv4" and .routing.rules[0].outboundTag=="rx-direct"' "$N" >/dev/null && ok "无 freedom 出站：自动添加带 UseIPv4 的 rx-direct" || bad "rx-direct 添加"
have xray && { xray run -test -config "$N" >/dev/null 2>&1 && ok "xray -test 通过（rx-direct）" || bad "xray -test rx-direct"; }
tools/pin-cores.sh --remove --core xray --config "$N" >/dev/null 2>&1; [ "$n0" = "$(jq -S . "$N")" ] && ok "移除时连同 rx-direct 一起删除" || bad "rx-direct 移除"
printf '// comment\n{"outbounds":[]}\n' >"$R/c.json"; tools/pin-cores.sh --apply --core xray --config "$R/c.json" >/dev/null 2>&1; [ "$(head -1 "$R/c.json")" = "// comment" ] && ok "非纯 JSON（带注释）不改动" || bad "带注释文件被改"
if have sing-box; then
  jq '. + {"bogus_unknown_field": 1}' tests/fixtures/sing-box.json >"$R/bad.json"; b0=$(cat "$R/bad.json")
  tools/pin-cores.sh --apply --core sing-box --config "$R/bad.json" >/dev/null 2>&1; [ "$b0" = "$(cat "$R/bad.json")" ] && ok "校验失败时不写回" || bad "校验失败仍写回"
fi
# 钉死审计分支：non_direct / after_other / incomplete / 系统规则豁免（fixture 的 warp/via-upstream 为非直连出站）
mkdir -p "$R/audit"
audit_out() { # 文件名 -> detect 全文（单元注入指向该配置）
  printf 'xray@audit.service\t/audit/%s\n' "$1" >"$T/units-audit"
  RX_UNITS_FILE="$T/units-audit" tools/detect-cores.sh 2>/dev/null
}
jq '.routing.rules = [{type:"field",ruleTag:"rithmexpress-domain",domain:["domain:rithmic.com"],outboundTag:"warp"},{type:"field",ruleTag:"rithmexpress-ip",ip:["38.65.210.64/28"],outboundTag:"warp"}] + .routing.rules' tests/fixtures/xray.json >"$R/audit/x-non.json"
audit_out x-non.json | grep 'x-non.json' | grep -q '指向非直连出站' && ok "审计: xray 钉死指向非直连 → non_direct" || bad "审计 non_direct (xray)"
jq '.routing.rules = .routing.rules + [{type:"field",ruleTag:"rithmexpress-domain",domain:["domain:rithmic.com"],outboundTag:"direct"},{type:"field",ruleTag:"rithmexpress-ip",ip:["38.65.210.64/28"],outboundTag:"direct"}]' tests/fixtures/xray.json >"$R/audit/x-after.json"
audit_out x-after.json | grep 'x-after.json' | grep -q '可能被截胡' && ok "审计: xray 钉死排在 warp 规则后 → after_other" || bad "审计 after_other (xray)"
jq '.routing.rules = [{type:"field",ruleTag:"rithmexpress-domain",domain:["domain:rithmic.com"],outboundTag:"direct"}] + .routing.rules' tests/fixtures/xray.json >"$R/audit/x-inc.json"
audit_out x-inc.json | grep 'x-inc.json' | grep -q '规则不完整' && ok "审计: xray 只有域名规则 → incomplete" || bad "审计 incomplete (xray)"
jq '.routing.rules = [{type:"field",inboundTag:["api"],outboundTag:"api"},{type:"field",domain:["domain:example.com"],outboundTag:"block"},{type:"field",ruleTag:"rithmexpress-domain",domain:["domain:rithmic.com"],outboundTag:"direct"},{type:"field",ruleTag:"rithmexpress-ip",ip:["38.65.210.64/28"],outboundTag:"direct"}] + .routing.rules' tests/fixtures/xray.json >"$R/audit/x-sys.json"
audit_out x-sys.json | grep 'x-sys.json' | grep -q '钉死规则: 已有$' && ok "审计: api/blackhole 前置系统规则不误报 after_other" || bad "审计系统规则豁免 (xray)"
jq '.route.rules = [{type:"logical",mode:"or",rules:[{domain_suffix:["rithmic.com"]},{ip_cidr:["38.65.210.64/28"]}],outbound:"via-upstream"}] + .route.rules' tests/fixtures/sing-box.json >"$R/audit/s-non.json"
printf 'sing-box.service\t/audit/s-non.json\n' >"$T/units-audit"
RX_UNITS_FILE="$T/units-audit" tools/detect-cores.sh 2>/dev/null | grep 's-non.json' | grep -q '指向非直连出站' && ok "审计: sing-box 钉死指向非直连 → non_direct" || bad "审计 non_direct (sing-box)"
jq '.route.rules = .route.rules + [{type:"logical",mode:"or",rules:[{domain_suffix:["rithmic.com"]},{ip_cidr:["38.65.210.64/28"]}],outbound:"direct"}]' tests/fixtures/sing-box.json >"$R/audit/s-after.json"
printf 'sing-box.service\t/audit/s-after.json\n' >"$T/units-audit"
RX_UNITS_FILE="$T/units-audit" tools/detect-cores.sh 2>/dev/null | grep 's-after.json' | grep -q '可能被截胡' && ok "审计: sing-box 钉死排在上游规则后 → after_other" || bad "审计 after_other (sing-box)"
# pin-cores: 软链接配置（备份/写回真实目标，链接保留）
mkdir -p "$R/real"; cp tests/fixtures/xray.json "$R/real/x.json"; ln -s "$R/real/x.json" "$R/link.json"
tools/pin-cores.sh --apply --core xray --config "$R/link.json" >/dev/null 2>&1 \
  && [ -L "$R/link.json" ] && jq -e '.routing.rules[0].ruleTag=="rithmexpress-domain"' "$R/real/x.json" >/dev/null \
  && ok "pin: 软链接写回真实文件且链接保留" || bad "pin 软链接"
tools/pin-cores.sh --remove --core xray --config "$R/link.json" >/dev/null 2>&1 \
  && [ -L "$R/link.json" ] && [ "$(jq -S . "$R/real/x.json")" = "$(jq -S . tests/fixtures/xray.json)" ] \
  && ok "pin: 软链接 --remove 往返一致" || bad "pin 软链接移除"
# pin-cores: --outbound 存在性/类型校验
cp tests/fixtures/xray.json "$R/ob.json"; ob0=$(cat "$R/ob.json")
tools/pin-cores.sh --apply --core xray --config "$R/ob.json" --outbound nope >/dev/null 2>&1; rc1=$?
tools/pin-cores.sh --apply --core xray --config "$R/ob.json" --outbound warp >/dev/null 2>&1; rc2=$?
[ $rc1 -ne 0 ] && [ $rc2 -ne 0 ] && [ "$ob0" = "$(cat "$R/ob.json")" ] && ok "pin: 非法 --outbound（不存在/非直连）被拦截且不写回" || bad "pin --outbound 校验"
tools/pin-cores.sh --apply --core xray --config "$R/ob.json" --outbound direct >/dev/null 2>&1 \
  && jq -e '.routing.rules[0].outboundTag=="direct"' "$R/ob.json" >/dev/null && ok "pin: 合法 --outbound direct 正常写入" || bad "pin --outbound direct"
# pin-cores: 校验用单元 ExecStart 里的非 PATH 二进制
printf '#!/bin/sh\nexit 1\n' >"$T/fake-xray-bad"; printf '#!/bin/sh\nexit 0\n' >"$T/fake-xray-ok"; chmod +x "$T/fake-xray-bad" "$T/fake-xray-ok"
cp tests/fixtures/xray.json "$R/fv.json"; fv0=$(cat "$R/fv.json")
printf 'xray@fake.service\t-\t{ path=%s ; argv[]=%s run -c /etc/xray/config.json ; }\n' "$T/fake-xray-bad" "$T/fake-xray-bad" >"$T/units-fake"
RX_UNITS_FILE="$T/units-fake" tools/pin-cores.sh --apply --core xray --config "$R/fv.json" --unit xray@fake.service >/dev/null 2>&1; rc1=$?
[ $rc1 -ne 0 ] && [ "$fv0" = "$(cat "$R/fv.json")" ] && ok "pin: 单元二进制校验失败时不写回（非 PATH 路径生效）" || bad "pin 单元二进制校验"
printf 'xray@fake.service\t-\t{ path=%s ; argv[]=%s run -c /etc/xray/config.json ; }\n' "$T/fake-xray-ok" "$T/fake-xray-ok" >"$T/units-fake"
RX_UNITS_FILE="$T/units-fake" tools/pin-cores.sh --apply --core xray --config "$R/fv.json" --unit xray@fake.service >/dev/null 2>&1 \
  && jq -e '.routing.rules[0].ruleTag=="rithmexpress-domain"' "$R/fv.json" >/dev/null && ok "pin: 单元二进制校验通过后写入" || bad "pin 单元二进制校验通过"
unset RX_ROOT

echo "== 片段 / 客户端规则"
tools/gen-core-snippets.sh --core xray | grep -v '^//' | jq -s -e 'length==2 and .[0].outboundTag=="direct"' >/dev/null && ok "xray 片段为合法 JSON" || bad "xray 片段"
tools/gen-core-snippets.sh --core sing-box --outbound out-direct | grep -v '^//' | jq -e '.type=="logical" and .mode=="or" and (.rules|length)==2 and .outbound=="out-direct"' >/dev/null && ok "sing-box 片段为 logical/or + --outbound" || bad "sing-box 片段"
h=$(tools/gen-core-snippets.sh --core hysteria2); [ "$(grep -c '    - direct(' <<<"$h")" = $(( $(domains|wc -l) + $(cidrs|wc -l) )) ] && grep -q 'direct(suffix:rithmic.com)' <<<"$h" && ok "hysteria2 ACL 片段" || bad "hysteria2 片段"
tools/gen-client-rules.sh --format mihomo >/dev/null 2>&1 && bad "mihomo 无 --group 应失败" || ok "mihomo 需要 --group"
M=$(tools/gen-client-rules.sh --group "My Proxy" --format mihomo)
[ "$(grep -c ',My Proxy' <<<"$M")" = $(( $(domains|wc -l) + $(cidrs|wc -l) )) ] && [ "$(grep -c 'IP-CIDR,.*,no-resolve$' <<<"$M")" = "$(cidrs|wc -l)" ] && ok "mihomo 规则全部指向用户组（IP 带 no-resolve）" || bad "mihomo 规则"
! grep -qiE 'name: *RITHMIC|,RITHMIC(,|$)' <<<"$M" && ok "不另建 RITHMIC 分组" || bad "出现 RITHMIC 分组"
M_ESC=$(tools/gen-client-rules.sh --group "US: Proxy" --format mihomo)
grep -q "^  - 'DOMAIN-SUFFIX,rithmic.com,US: Proxy'$" <<<"$M_ESC" && ok "mihomo 含冒号组名自动单引号转义" || bad "mihomo YAML 转义"
M_FI=$(tools/gen-client-rules.sh --format mihomo-fakeip-filter)
grep -q "^  - '+.rithmic.com'$" <<<"$M_FI" && ok "mihomo-fakeip-filter 生成正确" || bad "mihomo-fakeip-filter"
tools/gen-client-rules.sh --group PROXY --format mihomo-provider -o "$T/prov/rithmexpress.yaml" >/dev/null 2>&1
if have mihomo; then
  mkdir -p "$T/mh/rule_provider"; cp "$T/prov/rithmexpress.yaml" "$T/mh/rule_provider/"
  { echo "mixed-port: 17890"; echo "mode: rule"; echo "proxies:"; echo "  - {name: n1, type: socks5, server: 192.0.2.1, port: 1080}"
    echo "proxy-groups:"; echo "  - {name: My Proxy, type: select, proxies: [n1, DIRECT]}"
    echo "rule-providers:"; echo "  rithmexpress: {type: file, behavior: classical, format: yaml, path: ./rule_provider/rithmexpress.yaml}"
    echo "rules:"; echo "$M"; echo "  - RULE-SET,rithmexpress,My Proxy"; echo "  - MATCH,DIRECT"; } >"$T/mh/config.yaml"
  mihomo -t -d "$T/mh" -f "$T/mh/config.yaml" >"$T/mt" 2>&1 && ok "mihomo -t 通过（规则行 + rule-provider）" || { bad "mihomo -t"; tail -5 "$T/mt"; }
else skip "mihomo 未安装"; fi
SBR=$(tools/gen-client-rules.sh --group proxy --format sing-box); tools/gen-client-rules.sh --format sing-box-ruleset -o "$T/rs.json" >/dev/null 2>&1
jq -e '.type=="logical" and .mode=="or" and .outbound=="proxy" and (.rules|length)==2 and (.rules[0].domain_suffix|length)>=6 and (.rules[1].ip_cidr|length)>20' <<<"$SBR" >/dev/null \
  && jq -e '.version==1 and (.rules|length)==2 and (.rules[0].domain_suffix|length)>=6 and (.rules[1].ip_cidr|length)>20' "$T/rs.json" >/dev/null \
  && ok "sing-box 规则（logical/or）/ 规则集（独立 OR 条目）结构" || bad "sing-box 规则结构"
tools/gen-client-rules.sh --format sing-box-ruleset --no-ip | jq -e '.version==1 and (.rules|length)==1 and (.rules[0]|has("ip_cidr")|not)' >/dev/null && ok "sing-box-ruleset --no-ip" || bad "sing-box-ruleset --no-ip"
if have sing-box; then
  jq -n --argjson r "$SBR" --arg p "$T/rs.json" '{log:{level:"warn"},inbounds:[{type:"mixed",tag:"in",listen:"127.0.0.1",listen_port:17891}],
    outbounds:[{type:"socks",tag:"proxy",server:"192.0.2.1",server_port:1080},{type:"direct",tag:"direct"}],
    route:{rule_set:[{tag:"rithmexpress",type:"local",format:"source",path:$p}],rules:[$r,{rule_set:"rithmexpress",outbound:"proxy"}],final:"direct"}}' >"$T/sb.json"
  sing-box check -c "$T/sb.json" >"$T/sbc" 2>&1 && ok "sing-box check 通过（logical/or 规则 + rule_set）" || { bad "sing-box check"; tail -5 "$T/sbc"; }
  sing-box rule-set compile -o "$T/rs.srs" "$T/rs.json" >/dev/null 2>&1 && [ -s "$T/rs.srs" ] && ok "sing-box rule-set compile 通过" || bad "rule-set compile"
else skip "sing-box 未安装"; fi
tools/gen-client-rules.sh --group P --format mihomo --no-ip | grep IP-CIDR >/dev/null && bad "--no-ip 仍有 IP" || ok "--no-ip"
M_TS=$(tools/gen-client-rules.sh --group "Proxy " --format mihomo)
grep -q "^  - 'DOMAIN-SUFFIX,rithmic.com,Proxy '$" <<<"$M_TS" && ok "mihomo 尾随空格组名自动单引号转义" || bad "mihomo 尾随空格转义"
e=0; for s in install.sh tools/pin-cores.sh tools/gen-client-rules.sh tools/detect-cores.sh tools/latency-test.sh tools/route-check.sh tools/gen-core-snippets.sh; do
  h=$("./$s" --help 2>&1) || e=1
  [ -n "$h" ] || e=1
  printf '%s
' "$h" | grep -q '^set -' && e=1
done
[ $e = 0 ] && ok "各脚本 --help 只输出注释块（无代码行泄漏）" || bad "--help 泄漏代码行"

echo "== 只读工具冒烟（不联网也可运行）"
tools/route-check.sh --host 203.0.113.10 >"$T/rc" 2>&1 && grep -q '未在清单' "$T/rc" && ok "route-check 运行并标出不在清单的地址" || { bad "route-check"; tail -5 "$T/rc"; }
tools/route-check.sh --hops 999 >/dev/null 2>&1 && bad "非法 --hops 应失败" || ok "非法 --hops 被拒绝"
tools/latency-test.sh --target 127.0.0.1:1 -n 1 -t 1 --interval 0 --csv >"$T/lt" 2>&1 && grep -q '^127.0.0.1,127.0.0.1,127.0.0.1,1,-,-,-,0,1,,,-,-$' "$T/lt" && ok "latency-test 失败连接记为 0/1（含 p95/jitter 列）" || { bad "latency-test"; cat "$T/lt"; }
RX_LATENCY_ENGINE=bash tools/latency-test.sh --target 127.0.0.1:1 -n 1 -t 1 --interval 0 --csv >"$T/ltb" 2>&1 && grep -q '^127.0.0.1,127.0.0.1,127.0.0.1,1,-,-,-,0,1,,,-,-$' "$T/ltb" && ok "latency-test bash 回退引擎正常" || { bad "latency-test bash 引擎"; cat "$T/ltb"; }
tools/latency-test.sh -t 0 >/dev/null 2>&1 && bad "非法 -t 应失败" || ok "非法 -t 被拒绝"
tools/latency-test.sh --region nonexistent >/dev/null 2>&1 && bad "无匹配 --region 应失败" || ok "无匹配 --region 被拒绝"
tools/latency-test.sh --target 127.0.0.1:99999 -n 1 >/dev/null 2>&1 && bad "非法端口 99999 应失败" || ok "非法端口 99999 被拒绝"
tools/latency-test.sh --target 127.0.0.1:abc -n 1 >/dev/null 2>&1 && bad "非数字端口应失败" || ok "非数字端口被拒绝"
tools/latency-test.sh --target 127.0.0.1:0 -n 1 >/dev/null 2>&1 && bad "端口 0 应失败" || ok "端口 0 被拒绝"
if have python3; then
  python3 - "$T/lport" <<'PY' &
import socket, sys, time
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("127.0.0.1", 0)); srv.listen(8); srv.settimeout(15)
open(sys.argv[1], "w").write(str(srv.getsockname()[1]))
try:
    while True:
        c, _ = srv.accept(); c.close()
except OSError:
    pass
PY
  lpid=$!
  for i in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/lport" ] && break; sleep 0.2; done
  lport=$(cat "$T/lport" 2>/dev/null)
  loc=C.UTF-8; locale -a 2>/dev/null | grep -qi '^de_DE' && loc=de_DE.UTF-8
  if [ -n "$lport" ] && LC_ALL=$loc RX_LATENCY_ENGINE=bash tools/latency-test.sh --target "127.0.0.1:$lport" -n 3 -t 2 --interval 0 --csv >"$T/loc" 2>&1 \
     && grep -q ",3,3," "$T/loc" && ! grep -q ',-,-,-,' "$T/loc"; then
    ok "latency-test bash 引擎在 $loc 下计算正常（3/3）"
  else bad "latency-test locale 引擎"; cat "$T/loc" 2>/dev/null; fi
  kill $lpid 2>/dev/null || true
else skip "python3 未安装（locale 监听测试）"; fi
./rithmexpress help | grep 'client-rules' >/dev/null && ok "rithmexpress help" || bad "help"

echo "== 脱敏扫描器"
if [ -d .git ]; then bash scripts/scan-secrets.sh --tree-only >"$T/ss" 2>&1 && ok "scan-secrets（工作树）通过" || { bad "scan-secrets"; grep LEAK "$T/ss" | head; }; else skip "非 git 仓库"; fi
G="$T/sg"; mkdir -p "$G/scripts" "$G/lists"; cp scripts/scan-secrets.sh "$G/scripts/"; cp lists/rithmic-cidrs.txt "$G/lists/"
( cd "$G" && git init -q && git config user.email t@example.invalid && git config user.name t
  SS(){ bash scripts/scan-secrets.sh "$@" >/dev/null 2>&1; echo $?; }
  printf ".scan-extra\n" >.gitignore; echo "probe 38.65.210.66 ok" >a.md; [ "$(SS --tree-only)" = 0 ] && echo P1 || echo F1
  echo "server $(ipj 203 0 114 7)" >b.md; [ "$(SS --tree-only)" = 1 ] && echo P2 || echo F2; rm b.md
  echo "zz-secret-literal" >.scan-extra; echo "x zz-secret-literal" >c.md; [ "$(SS --tree-only)" = 1 ] && echo P3 || echo F3; rm c.md
  echo "1.2.3.0/24" >>lists/rithmic-cidrs.txt; echo "h $(ipj 1 2 3 9)" >d.md; [ "$(SS --tree-only)" = 0 ] && echo P4 || echo F4; rm d.md
  echo "home 9.9.9.0/8" >>lists/rithmic-cidrs.txt; echo "h $(ipj 9 8 7 6)" >e.md; [ "$(SS --tree-only)" = 1 ] && echo P5 || echo F5; rm e.md
  echo "gw.rlog" >x.rlog; [ "$(SS --tree-only)" = 1 ] && echo P6 || echo F6; rm x.rlog
  echo "leak $(ipj 203 0 114 8)" >h.md; git add -A >/dev/null; git commit -qm a; git rm -q h.md; git commit -qm b; [ "$(SS)" = 1 ] && echo P7 || echo F7
  echo "ver $(ipj 1 08 09 1)" >i.md; bash scripts/scan-secrets.sh --tree-only >o.txt 2>&1; _rc=$?
  [ $_rc = 1 ] && ! grep -q 'too great' o.txt && echo P8 || echo F8; rm i.md o.txt
) >"$T/sgo" 2>&1
for i in 1 2 3 4 5 6 7 8; do grep -qx "P$i" "$T/sgo" && ok "扫描器回归 #$i" || bad "扫描器回归 #$i"; done

echo "== 结果: PASS=$P FAIL=$F SKIP=$S"
[ $F = 0 ]
