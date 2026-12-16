# 版本历史

## v1.2.0

缺陷修复与边界加固（对应 Issue #2），无新功能、无配置格式变化：

- 修复官方 sing-box systemd 单元解析：`-D`（工作目录）不再被误当配置路径，支持 `--config-directory` 与 xray `-d`，drop-in 覆写取最后一条 ExecStart。
- 钉死审计更可信：指向非直连出站、xray 缺域名/IP 规则、排在其他转发规则之后分别告警；`blackhole/dns/api` 等系统规则不再误报；提示钉死出站未设 IPv4 优先策略。
- `pin-cores` 更安全：软链接配置写回真实文件并保留链接；校验使用单元里的二进制路径；显式 `--outbound` 必须是已存在的直连出站。
- 前导零数字（`08/09`）不再让 IP 计算与脱敏扫描崩溃；延迟测试校验端口并修复非 C locale 下耗时算错。
- 路由检查识别更多隧道接口、逐目标标注是否走隧道、提示策略路由；安装检查显示网卡实际队列，开机加载增加 `sch_fq`。
- 客户端规则组名含尾随空格等特殊字符时自动转义；各脚本 `--help` 不再泄漏代码行。
- 新增最小 CI（bash -n + shellcheck + 回归测试）与 Issue/PR 模板。

验证：CI 假根目录回归全绿；真实 VPS 未做真机验收，升级后建议先跑 `rithmexpress check` 与 `rithmexpress detect` 只读确认。

## v1.1.0

- sing-box 钉死改用 `logical/or` 规则（纯 IP 连接不再漏过），保留前置 `sniff/hijack-dns`，旧版 AND 规则自动升级。
- 延迟测试去噪（单进程 python3 引擎、p95/jitter），核心审计提示 Xray `connIdle`。
