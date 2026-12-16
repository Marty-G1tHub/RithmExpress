#!/usr/bin/env bash
# 生成客户端分流规则：Rithmic / ATAS 的域名后缀与网段 → 你指定的【已有】代理组（不另建分组）。
#   tools/gen-client-rules.sh --group PROXY --format mihomo            # 规则行，粘到 rules: 里 MATCH / GEOIP 之前
#   tools/gen-client-rules.sh --group PROXY --format mihomo-provider -o out/rithmexpress.yaml
#                                                                      # classical rule-provider 文件 + 用法提示
#   tools/gen-client-rules.sh --format mihomo-fakeip-filter            # mihomo / OpenClash dns.fake-ip-filter 条目
#   tools/gen-client-rules.sh --group proxy --format sing-box          # route.rules 的一条 logical/or 规则（JSON）
#   tools/gen-client-rules.sh --format sing-box-ruleset -o out/rithmexpress.json
#                                                                      # sing-box 源格式规则集（route 里用 rule_set 引用）
# 选项：--no-ip（只出域名规则）  -o FILE（写文件，权限 644；默认 stdout）
# 适用：OpenClash / Clash Verge / mihomo；sing-box / NetProxy 等 sing-box 内核客户端。
set -euo pipefail
# shellcheck source=../lib/common.sh
. "$(dirname "$(readlink -f "$0")")/../lib/common.sh"
GROUP=""; FMT=""; OUTF=""; NOIP=0
while [ $# -gt 0 ]; do
  case "$1" in --group) GROUP="${2:?}"; shift ;; --format) FMT="${2:?}"; shift ;; -o|--out) OUTF="${2:?}"; shift ;; --no-ip) NOIP=1 ;;
    -h|--help) print_help "$0"; exit 0 ;; *) die "未知参数: $1" ;; esac; shift
done
case "$FMT" in
  mihomo|mihomo-provider|mihomo-fakeip-filter|sing-box|sing-box-ruleset) ;;
  "") die "需要 --format mihomo|mihomo-provider|mihomo-fakeip-filter|sing-box|sing-box-ruleset" ;;
  *) die "未知格式: $FMT" ;;
esac
case "$FMT" in mihomo|sing-box) [ -n "$GROUP" ] || die "--format $FMT 需要 --group <你已有的代理组/出站 tag 名>";; esac
[[ "$GROUP" != *,* && "$GROUP" != *$'\n'* ]] || die "组名不能含逗号或换行"
ipl() { [ $NOIP = 1 ] || cidrs; }
STAMP="RithmExpress $RX_VERSION · $(domains | wc -l) 域名 / $(ipl | wc -l) 网段 · 来源见 lists/SOURCES.md"

# 若组名含 YAML 保留字符/首尾空白（如 ": "、"#"、尾随空格），用单引号安全包裹；普通组名保持裸行兼容现有用法
yaml_rule() { # 整行 组名
  local s=$1 g=${2:-} sq="'" re_special re_lead
  re_special="[]['\":#{}]"
  re_lead='^[[:space:]*?&!|>@`%]'
  if [[ "$s" =~ $re_special || "$g" =~ $re_lead || "$g" =~ [[:space:]]$ ]]; then
    printf "  - '%s'\n" "${s//"$sq"/"$sq$sq"}"
  else
    printf '  - %s\n' "$s"
  fi
}

gen() {
  case "$FMT" in
    mihomo)
      echo "  # --- RithmExpress: Rithmic / ATAS → $GROUP（$STAMP）。放在 GEOIP / MATCH 之前 ---"
      domains | while read -r d; do yaml_rule "DOMAIN-SUFFIX,$d,$GROUP" "$GROUP"; done
      ipl | while read -r c; do yaml_rule "IP-CIDR,$c,$GROUP,no-resolve" "$GROUP"; done ;;
    mihomo-provider)
      echo "# $STAMP"
      echo "# 用法（mihomo / OpenClash）："
      echo "#   rule-providers:"
      echo "#     rithmexpress: {type: file, behavior: classical, format: yaml, path: ./rule_provider/rithmexpress.yaml}"
      echo "#   rules:"
      echo "#     - RULE-SET,rithmexpress,${GROUP:-<你的代理组>}"
      echo "payload:"
      domains | while read -r d; do echo "  - DOMAIN-SUFFIX,$d"; done
      ipl | while read -r c; do echo "  - IP-CIDR,$c,no-resolve"; done ;;
    mihomo-fakeip-filter)
      echo "# $STAMP"
      echo "# 用法（mihomo / OpenClash）：粘到 dns.fake-ip-filter 列表下，让客户端解析真实 IP 而非 198.18.x.x"
      domains | while read -r d; do printf "  - '+.%s'\n" "$d"; done ;;
    sing-box)
      have jq || die "需要 jq"
      jq -n --argjson d "$(domains | jq -Rn '[inputs]')" --argjson c "$(ipl | jq -Rn '[inputs]')" --arg g "$GROUP" \
        'if ($c|length)>0 then {type:"logical",mode:"or",rules:[{domain_suffix:$d},{ip_cidr:$c}],outbound:$g} else {domain_suffix:$d,outbound:$g} end' ;;
    sing-box-ruleset)
      have jq || die "需要 jq"
      jq -n --argjson d "$(domains | jq -Rn '[inputs]')" --argjson c "$(ipl | jq -Rn '[inputs]')" \
        '{version:1,rules:([{domain_suffix:$d}] + (if ($c|length)>0 then [{ip_cidr:$c}] else [] end))}' ;;
  esac
}
if [ -n "$OUTF" ]; then
  mkdir -p "$(dirname "$OUTF")"; gen >"$OUTF"; chmod 644 "$OUTF"; log "已写入 $OUTF"
  case "$FMT" in
    sing-box-ruleset) log "sing-box 用法：route.rule_set 加 {\"tag\":\"rithmexpress\",\"type\":\"local\",\"format\":\"source\",\"path\":\"$OUTF\"}，route.rules 最前加 {\"rule_set\":\"rithmexpress\",\"outbound\":\"${GROUP:-<你的出站>}\"}" ;;
    mihomo-provider) log "mihomo 用法见文件头注释（RULE-SET,rithmexpress,${GROUP:-<你的代理组>}）" ;;
    mihomo-fakeip-filter) log "mihomo 用法：把文件内容合并到 dns.fake-ip-filter" ;;
  esac
else gen; fi
