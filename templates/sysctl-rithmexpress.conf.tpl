# RithmExpress 服务器调优（由 install.sh --apply 生成；卸载：install.sh --uninstall 会删除本文件并恢复安装前的值）
# 文件名 99-zz-* 保证排在 /etc/sysctl.d 最后加载（含 99-sysctl.conf），不被其他文件覆盖。改动只需重新加载 sysctl，无需重启服务。
@@BBR_BLOCK@@
# 空闲后不重新慢启动：行情流时忙时闲，突发时不被压回小拥塞窗口
net.ipv4.tcp_slow_start_after_idle=0
# PMTU 黑洞时自动探测降 MSS（中间盒丢 ICMP 时防止大包卡死）
net.ipv4.tcp_mtu_probing=1
# 开了 SO_KEEPALIVE 但未自设参数的套接字：空闲 @@KA_TIME@@s 开始探测、间隔 @@KA_INTVL@@s、@@KA_PROBES@@ 次失败判死（内核默认 2 小时太久）
net.ipv4.tcp_keepalive_time=@@KA_TIME@@
net.ipv4.tcp_keepalive_intvl=@@KA_INTVL@@
net.ipv4.tcp_keepalive_probes=@@KA_PROBES@@
# 未发送队列上限：减少应用层排队延迟（配合 fq），对吞吐影响很小
net.ipv4.tcp_notsent_lowat=131072
# TCP 自动调优上限 @@BUF_MB@@MB（长肥管道：带宽 × RTT 的 BDP 常超过内核默认 4/6MB 上限）
net.ipv4.tcp_rmem=4096 131072 @@BUF_BYTES@@
net.ipv4.tcp_wmem=4096 65536 @@BUF_BYTES@@
net.core.rmem_max=@@BUF_BYTES@@
net.core.wmem_max=@@BUF_BYTES@@
