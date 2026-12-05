#!/usr/bin/env bash
# 打印服务端“Rithmic / ATAS 直连钉死”片段（从 lists/ 生成），粘到你自己的代理配置里，放在所有其他路由规则之前
# （尤其是把流量导向 WARP / WireGuard / 其他上游的规则之前）。不读不改任何本机配置。
#   tools/gen-core-snippets.sh --core xray      [--outbound direct]
#   tools/gen-core-snippets.sh --core sing-box  [--outbound direct]
#   tools/gen-core-snippets.sh --core hysteria2 [--outbound direct]
#   tools/gen-core-snippets.sh --core all
# --outbound：你配置里“本机直出”出站的 tag（xray 的 freedom、sing-box 的 direct、hysteria2 内置 direct）。
set -euo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
CORE=""; OUT=""
while [ $# -gt 0 ]; do
  case "$1" in --core) CORE="${2:?}"; shift ;; --outbound) OUT="${2:?}"; shift ;; -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; *) die "未知参数: $1" ;; esac; shift
done
[ -n "$CORE" ] || die "需要 --core xray|sing-box|hysteria2|all"
have jq || die "需要 jq（apt install -y jq）"
D=$(domains | jq -Rn '[inputs]'); C=$(cidrs | jq -Rn '[inputs]')

xray_rules() { # tag -> JSON 数组（两条规则）
  jq -n --argjson d "$D" --argjson c "$C" --arg t "$1" \
    '[{type:"field",domain:($d|map("domain:"+.)),outboundTag:$t},{type:"field",ip:$c,outboundTag:$t}]'
}
# sing-box 单条规则内多字段为逻辑 AND，必须用 logical/or，否则纯 IP 行情连接会因缺少域名而漏过
singbox_rule() {
  jq -n --argjson d "$D" --argjson c "$C" --arg t "$1" \
    '{type:"logical",mode:"or",rules:[{domain_suffix:$d},{ip_cidr:$c}],outbound:$t}'
}
hy2_acl() { local t=$1 x; while read -r x; do echo "    - $t(suffix:$x)"; done < <(domains); while read -r x; do echo "    - $t($x)"; done < <(cidrs); }

emit() {
  case "$1" in
    xray)
      echo "// Xray：插到 routing.rules 数组最前面（tag \"${OUT:-direct}\" 必须是 outbounds 里 protocol=freedom 的出站）"
      echo "// 若 routing.domainStrategy 为 AsIs，IP 规则只匹配客户端直接给 IP 的连接；域名规则覆盖按域名连接的情况。"
      echo "// 双栈 VPS 建议给该 freedom 出站配置 \"settings\": {\"domainStrategy\": \"UseIPv4\"}，避免 IPv6 绕远。"
      xray_rules "${OUT:-direct}" | jq '.[]' ;;
    sing-box)
      echo "// sing-box：插到 route.rules 中 sniff / hijack-dns 等预处理动作之后、WARP/上游分流规则之前（\"${OUT:-direct}\" 须为 type=direct 出站）"
      echo "// 使用 logical/or 同时独立匹配域名与纯 IP 连接（单规则混写 domain_suffix + ip_cidr 会按 AND 匹配，导致纯 IP 连接漏过）。"
      singbox_rule "${OUT:-direct}" ;;
    hysteria2)
      echo "# Hysteria2 服务端（apernet/hysteria v2）：放在 acl.inline 列表最前面；${OUT:-direct} 是内置直连出站"
      echo "# 若已用 acl.file，把这些行（去掉行首的 - ）放到文件开头。"
      echo "acl:"; echo "  inline:"; hy2_acl "${OUT:-direct}" ;;
    *) die "不支持的 --core: $1" ;;
  esac
}
if [ "$CORE" = all ]; then for c in xray sing-box hysteria2; do emit "$c"; echo; done; else emit "$CORE"; fi
