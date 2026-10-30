# Rithmic / ATAS 端点清单：来源与置信度（2026-10 核实）

本清单驱动 RithmExpress 的全部生成器（服务端钉死片段、客户端规则）与路由/延迟检查。
原则：只收**有来源**的条目；用最紧前缀（官方段或 /32），**不收运营商大段**。端点会变，建议每季度复核（见文末“维护”）。

置信度：
- **高**：Rithmic 官方清单 + 注册局登记为 TheOmne.net, LLC（Rithmic 的网络实体），或注册局登记 + 实测解析；
- **中高**：官方清单但注册局未公开分配；或新加入且有证书/PTR 佐证；
- **中**：第三方清单 + PTR 正反解一致，或单一实测 IP；标注“会变”的以域名规则为准。

## 域名（DOMAIN-SUFFIX）

| 域名 | 用途 | 来源 | 置信度 |
|---|---|---|---|
| rithmic.com | 系统/网关 URI（ritpz* / rituz* / rprotocol.*）、AWS 亚洲网关、官网 | R\|Trader Pro / R\|API 连接参数（Rithmic 随账户下发）；EdgeClear KB；公共 DNS 解析 | 高 |
| rithmic.net | 同上（ritpz* 在四个域名下解析一致） | 连接参数；DNS 解析 | 高 |
| theomne.com | 同上（Omne = Rithmic 网络实体） | 连接参数；ARIN / rwhois 组织名 TheOmne.net | 高 |
| theomne.net | 同上 | 同上 | 高 |
| atas.net | ATAS 官网/帮助/账户（my.atas.net）；ATAS 服务器 PTR 为 *.atas.net | help.atas.net；PTR + 正向解析 | 高 |
| orderflowtrading.net | ATAS 前身 Order Flow Trading（OFT.Platform.exe）：updates.orderflowtrading.net（证书 *.updates.orderflowtrading.net）、部分 ATAS 服务器 PTR | help.atas.net（防火墙放行 OFT.Platform.exe）；TLS 证书与 PTR | 中高 |

注意：theomne.com / theomne.net 是**泛解析**（任何不存在的主机名都返回同一组地址），那些地址**不钉**（见“排除”）。

## 网段 / IP（IP-CIDR，客户端用 no-resolve）

| 前缀 | 来源 | 注册局 | 观测 | 置信度 |
|---|---|---|---|---|
| 38.79.0.80/28 | Rithmic 官方防火墙清单（EdgeClear KB 转载） | Cogent rwhois: TheOmne.net, LLC | rituz00100（测试系统） | 高 |
| 38.65.202.192/27 | 官方清单 | Cogent rwhois: TheOmne.net | ritpz01001 / ritpz04063 | 高 |
| 38.98.144.224/27 | 官方清单 | Cogent rwhois: TheOmne.net | live 成交/历史 | 高 |
| 38.65.210.64/28 | 官方清单 | Cogent rwhois: TheOmne.net | ritpz01000、PnL、rprotocol | 高 |
| 130.117.187.64/28 | 官方清单 | Cogent rwhois: TheOmne.net | ritpz23010（非芝加哥） | 高 |
| 216.57.156.160/28 | 官方清单 | ARIN: TheOmne.net, LLC | — | 高 |
| 184.105.22.224/27 | 官方清单 | HE 未公开 SWIP | ritpz01004、Repo、rprotocol | 中高 |
| 184.104.190.16/28 | 官方清单（原文 .17/28，规范化） | HE 未公开 SWIP | ritpz23011 | 中高 |
| 69.166.6.224/28 | 官方清单“新网段” | Xfernet，无再分配记录 | — | 中高 |
| 208.97.247.96/28 | Rithmic 2023 新清单（公开论坛用户转载 Rithmic 邮件，标 NEW） | ARIN: TheOmne.net, LLC（GTT） | live 行情 MD、rprotocol | 高 |
| 128.177.47.160/28 | — | ARIN: TheOmne.net, LLC（Zayo） | rprotocol.rithmic.com 多次解析稳定落在此段 | 高 |
| 38.65.1.112/28 | — | Cogent rwhois: TheOmne.net, LLC | 授权服务器 ritpz24013 | 高 |
| 216.66.0.130/32 | — | HE 段，无再分配记录 → 只钉 /32 | ritpz24050 与 rithmic.com 根域同 IP | 中 |
| 216.66.0.137/32、216.66.0.138/32 | 客户端实连观测（New York 网关，2026-10） | HE 段，与 .130 同组 → 只钉 /32 | NYC 网关登录 | 中 |
| 54.255.167.53/32 | Rithmic AWS 新加坡网关（rithmic.com 下解析） | AWS 弹性 IP | — | 中，**会变** |
| 18.183.109.168/32 | AWS 东京网关 | AWS | — | 中，**会变** |
| 43.198.248.244/32 | AWS 香港网关 | AWS | — | 中，**会变** |
| 43.201.64.150/32 | AWS 首尔网关 | AWS | — | 中，**会变** |
| 142.132.201.231/32、65.21.32.251/32、135.181.115.236/32 | 公开 VPS 帮助文档《ATAS 防火墙》（标注 2026-07 验证；TCP 6450） | Hetzner | PTR/正向一致：*.atas.net / *.orderflowtrading.net | 中，可能变 |
| 51.178.130.10/32 | 同上 | OVH | 同上 | 中，可能变 |

### 排除 / 存疑（未进清单）

| 前缀 / 地址 | 原因 |
|---|---|
| 104.153.226.0/27 | 官方清单明确“已退役”（ARIN 仍登记 The Omne, LLC） |
| 64.125.103.224/27 | 只见于 2023 转载清单；ARIN 再分配给其他公司，不是 Rithmic → 存疑，不收 |
| theomne.* 泛解析地址（216.177.143.4、35.227.192.226） | 不是 Rithmic 服务 |
| my.atas.net、atas.net CDN、updates.orderflowtrading.net 的单站点/CDN IP | 已被域名规则覆盖；CDN/单站点 IP 不钉 |

## 端口（参考）

- Rithmic：TCP 65000、64100、63100、56000、55555、44444、40000–41099；UDP 45454（官方防火墙清单）。
- ATAS：TCP 6450（公开 VPS 文档）。
- RithmExpress 的钉死/分流规则**不按端口**，只按域名与网段；端口仅用于 `tools/latency-test.sh`。

## 来源

- EdgeClear KB “Important Rithmic Firewall Ruleset”（转载 Rithmic：官方网段、新网段 69.166.6.224/28、退役 104.153.226.0/27、端口）
- EdgeClear R|Trader 设置页（旧版清单）
- ComputerBase 论坛帖（2023 年用户转载 Rithmic 清单：208.97.247.96/28、64.125.103.224/27）
- ARIN whois / Cogent rwhois（rwhois.cogentco.com:4321）
- help.atas.net（ATAS 防火墙：放行 OFT.Platform.exe）
- QuantVPS 帮助文档（ATAS 服务器 IP + TCP 6450，2026-07 验证）
- 公共 DNS 解析、PTR、TLS 证书核对（2026-10）

## 维护

1. 复核：`tools/route-check.sh`（解析 → 是否落在清单内 → 出口路由）；AWS / ATAS 的 /32 每季度用 DNS 复核一次。
2. 改清单后：重新生成客户端规则（`tools/gen-client-rules.sh`），服务端已钉死的跑 `tools/pin-cores.sh --apply`（幂等，按新清单替换）。
3. 只加有来源的条目，并在本表补一行。
