#!/usr/bin/env bash
# 卸载 RithmExpress：删除 sysctl 调优文件并恢复安装前的值；不改代理核心（钉死规则用 tools/pin-cores.sh --remove）。
exec "$(dirname "$(readlink -f "$0")")/install.sh" --uninstall "$@"
