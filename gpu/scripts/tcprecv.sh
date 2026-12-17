#!/system/bin/sh
# tcprecv.sh —— 设备侧接收（78-87 MB/s，比 adb push 的 11.7 MB/s 快 7 倍）
# 用法：先改下面两行，再 su -c 'sh tcprecv.sh'
set -u
PC=192.168.31.112
PORT=9000
DST=/data/local/tmp/vm/woa11base.qcow2
BB=/data/adb/ksu/bin/busybox
OFF=$(stat -c %s "$DST" 2>/dev/null || echo 0)
echo "resume from $OFF"
$BB nc $PC $PORT | $BB dd of="$DST" bs=1M seek=$OFF conv=notrunc,sparse 2>&1 | tail -2
ls -la "$DST"
