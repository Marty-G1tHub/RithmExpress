# RithmExpress

Rithmic / ATAS 行情线路优化工具包，适用于任意 Ubuntu / Debian VPS（独立项目，不依赖任何特定代理部署脚本）。
*A standalone toolkit for tuning a generic Ubuntu/Debian VPS for Rithmic / ATAS market data: curated endpoint lists, server TCP tuning, route & latency checks, server-side direct pins for xray / sing-box / hysteria2, and client rule generators for mihomo / sing-box.*

> 适用场景：你在一台 VPS 上跑代理（xray / sing-box / hysteria2 任意组合，或者暂时还没有），客户端用 ATAS / R|Trader Pro / R|API 连 Rithmic，希望行情连接**稳定、直出、不被 WARP / 其他上游抢走**。
> 本工具**不假设**你的 VPS 在哪、到 Rithmic 走哪条线路（芝加哥、纽约、AWS 亚洲网关都可能），一律以本机实测为准。

## 功能

| 模块 | 作用 | 是否改系统 |
|---|---|---|
| `lists/` | Rithmic / ATAS 域名与网段清单，附来源与置信度（`lists/SOURCES.md`） | — |
| `install.sh` | 服务器调优：BBR + fq（内核支持时）、空闲不慢启动、PMTU 探测、TCP keepalive、缓冲上限 | `--apply` 才改；可回滚 |
| `tools/route-check.sh` | 解析 → 是否落在清单 → 本机出口（含 IPv6/AAAA 双栈与隧道接口提示）→ 可选 mtr / traceroute | 只读 |
| `tools/latency-test.sh` | 到网关的 TCP 建连延迟（min/avg/p95/max/jitter，优先单进程 python3 去 fork 噪底）+ 可选 ICMP / CSV / `--region` | 只读 |
| `tools/detect-cores.sh` | 检测 xray / sing-box / hysteria2：二进制、systemd 单元（含 `-confdir`）、配置路径、钉死状态与顺序、Xray `connIdle` 审计 | 只读 |
| `tools/gen-core-snippets.sh` | 打印服务端“直连钉死”片段（xray 两条规则 / sing-box `logical/or` 规则 / hysteria2 ACL） | 只打印 |
| `tools/pin-cores.sh` | 把钉死规则自动插到 xray / sing-box 路由规则最前（sing-box 自动保留前置 `sniff`/`hijack-dns`）；备份、校验、默认不重启 | `--apply` / `--remove` |
| `tools/gen-client-rules.sh` | 客户端规则：mihomo（规则行 / rule-provider / fake-ip-filter）、sing-box（`logical/or` / 源规则集）；指向**你已有的代理组** | 只生成 |

## 快速开始

```bash
sudo apt-get update && sudo apt-get install -y git jq   # 可选：mtr-tiny traceroute python3
git clone https://github.com/Marty-G1tHub/RithmExpress.git && cd RithmExpress
sudo ./install.sh                 # 只读检查：当前值 / 计划改动 / 已装代理核心
sudo ./install.sh --apply         # 写入调优（自动备份原值），并安装命令 rithmexpress
rithmexpress latency              # 到 Rithmic / ATAS 网关的延迟（支持 --region chi|nyc|asia|atas）
rithmexpress route                # 出口路由检查（支持 --region / --trace）
```

回滚：`sudo ./install.sh --uninstall`（或 `sudo rithmexpress uninstall`）——删除调优文件，按安装前记录的原值恢复，删除命令链接；备份保留在 `/var/backups/rithmexpress/`。注意：若正从已安装的 `/opt/rithmexpress` 运行卸载（`sudo rithmexpress uninstall`），工具目录本身会保留并给出提示（不删正在执行的脚本目录），卸载后手动 `sudo rm -rf /opt/rithmexpress` 即可；从 clone 目录运行 `./install.sh --uninstall` 则会一并删除 `/opt/rithmexpress`。

## 服务器调优（install.sh）

写入 `/etc/sysctl.d/99-zz-rithmexpress.conf`（文件名保证最后加载），立即生效，**不重启任何服务**：

| 键 | 值 | 目的 |
|---|---|---|
| `net.core.default_qdisc` / `net.ipv4.tcp_congestion_control` | `fq` / `bbr` | 长距离链路吞吐与排队延迟更稳（内核不支持则跳过；`--no-bbr` 保留现状） |
| `net.ipv4.tcp_slow_start_after_idle` | `0` | 行情时忙时闲，突发时不被压回小窗口 |
| `net.ipv4.tcp_mtu_probing` | `1` | 中间盒丢 ICMP 时防止大包卡死 |
| `net.ipv4.tcp_keepalive_time/intvl/probes` | `120/30/5`（`--keepalive T,I,P`） | 开了 SO_KEEPALIVE 且未自设参数的连接更快发现断线（默认 2 小时） |
| `net.ipv4.tcp_notsent_lowat` | `131072` | 减少应用层排队延迟 |
| `tcp_rmem` / `tcp_wmem` / `rmem_max` / `wmem_max` | 上限 16MB（`--buf-mb N`） | 带宽 × RTT 较大时不被缓冲上限卡住 |

- 首次 `--apply` 把这些键的原值记到 `/var/lib/rithmexpress/orig.env`；重复 `--apply` 只更新配置、不覆盖原值。
- `--check` 会列出其他 sysctl 文件里设置了同名键的地方（卸载后它们重新生效）；`default_qdisc` 行还会只读显示默认网卡的实际队列（`tc qdisc`）——sysctl 默认值改了不等于已启动网卡立即切换，与计划不同需重启或手动 `tc` 切换。
- 容器 / 老内核里不存在的键会警告并跳过。
- 注意：Go 实现的代理核心（xray / sing-box / hysteria2）会在套接字层自设保活参数；若实盘中静默连接（如 Order / PnL Plant）偶发断流，请同时留意 Xray `policy.levels.0.connIdle`（默认 300s，`rithmexpress detect` 会提示）。

## 服务端“直连钉死”（可选）

如果 VPS 上的代理把部分流量导向 WARP / WireGuard / 另一层上游，Rithmic 流量可能被误分流，导致延迟变大或连接被重置。钉死 = 在路由分流规则**最前面**加一条“Rithmic / ATAS 域名或网段 → 本机直出”。

```bash
rithmexpress detect                       # 看检测到了哪些核心、配置在哪、规则顺序与 connIdle 审计
sudo rithmexpress pin --check             # 只读：将做什么
sudo rithmexpress pin --apply             # 备份 → 插入 → xray -test / sing-box check 校验 → 写回（默认不重启）
sudo systemctl restart <你的单元>          # 或加 --restart（会断开现有连接几秒）
sudo rithmexpress pin --remove            # 移除（同样备份、校验）
```

- 自定义路径：`rithmexpress pin --apply --core xray --config /path/to/config.json [--outbound 直连出站tag] [--unit 单元名]`。
- 直连出站自动选择：xray 第一个带 tag 的 `freedom`，sing-box 第一个带 tag 的 `direct`；都没有时新增 `rx-direct`（xray 附带 `domainStrategy: UseIPv4`，移除时一并删除）。
- **sing-box 语义与顺序**：服务端钉死采用 `type: "logical", mode: "or"` 独立匹配 `domain_suffix` 与 `ip_cidr`（避免单规则混写按 `AND` 匹配导致纯 IP 行情连接漏过），并自动插入在配置开头连续的 `sniff` / `resolve` / `hijack-dns` 预处理动作之后；v1.0.0 旧版合并规则在重新 `pin --apply` 时会自动升级。
- 带注释的 JSON、多文件目录不会自动修改，请用 `rithmexpress snippets --core xray|sing-box` 手动粘贴。配置文件是软链接时，备份与写回作用于真实目标、保留链接；显式 `--outbound` 必须是已存在的直连出站（xray `freedom` / sing-box `direct`），否则拒绝写入；校验优先用 systemd 单元 `ExecStart` 里的二进制路径（非 PATH 部署也能校验）。
- `rithmexpress detect` 的钉死审计区分：指向非直连出站（假钉死）、xray 缺域名/IP 规则、排在其他转发规则之后（`blackhole`/`dns`/`api` 等系统规则不算截胡），并提示钉死出站未设 IPv4 优先策略（`UseIPv4` / `ipv4_only`）。
- **Hysteria2**（apernet/hysteria v2）使用 YAML ACL，不自动修改：`rithmexpress snippets --core hysteria2` 生成 `acl.inline` 行，放在最前面。
- 清单更新后重新 `pin --apply` 即可（幂等，按新清单替换）。

## 客户端规则

规则指向你**已有**的代理组 / 出站（例如 `PROXY`、`节点选择`、`proxy`），不额外创建 Rithmic 分组：

```bash
# mihomo / OpenClash：直接粘到 rules: 里，GEOIP / MATCH 之前（含冒号等特殊组名会自动引号转义）
rithmexpress client-rules --group PROXY --format mihomo
# mihomo rule-provider 文件（classical），配置里用 RULE-SET,rithmexpress,PROXY
rithmexpress client-rules --group PROXY --format mihomo-provider -o out/rithmexpress.yaml
# mihomo / OpenClash Fake-IP 过滤条目（粘到 dns.fake-ip-filter）
rithmexpress client-rules --format mihomo-fakeip-filter
# sing-box：route.rules 的一条 logical/or 规则
rithmexpress client-rules --group proxy --format sing-box
# sing-box 源格式规则集（拆分为独立域名 / IP 条目，可再 sing-box rule-set compile 成 .srs）
rithmexpress client-rules --format sing-box-ruleset -o out/rithmexpress.json
```

IP 规则带 `no-resolve`（客户端拿到网关纯 IP 时命中，不触发 DNS）。只要域名规则：加 `--no-ip`。

## 清单维护

- 来源、置信度、排除项：`lists/SOURCES.md`。只收有来源的条目；不收运营商大段；AWS / ATAS 的 /32 可能变化（以域名规则为准），建议每季度用 `rithmexpress route` 复核。
- 延迟测试目标：`lists/probe-targets.txt`（`标签 主机 端口`，已覆盖芝加哥、纽约、AWS 亚洲与 ATAS；可用 `--region chi|nyc|asia|atas` 筛选）。

## 安全与开发

- 所有修改都先备份到 `/var/backups/rithmexpress/<时间戳>/`（目录 700）；不收集、不上传任何数据；延迟测试只做 TCP 握手。
- 测试（不碰真实系统，全部在临时假根目录里）：`bash tests/test.sh`（可选依赖 shellcheck / mihomo / sing-box / xray / python3，缺失时 SKIP）。
- 版本历史见 `CHANGELOG.md`。
- 每个 clone 运行一次 `scripts/install-hooks.sh`：提交 / 推送前强制跑 `scripts/scan-secrets.sh`（工作树 + 历史）。把自己的真实 IP 等字面量逐行写进 `.scan-extra`（已 gitignore）。不要使用 `--no-verify`。

## 目录

```
install.sh / uninstall.sh / rithmexpress   安装、卸载、命令入口
lib/common.sh                              公共函数（清单、CIDR、sysctl、备份）
lists/                                     域名 / 网段 / 探测目标 / 来源说明
templates/sysctl-rithmexpress.conf.tpl     sysctl 模板
tools/                                     route-check / latency-test / detect-cores / gen-core-snippets / pin-cores / gen-client-rules
tests/                                     test.sh + fixtures
scripts/ .githooks/                        脱敏扫描与 git 钩子
```
