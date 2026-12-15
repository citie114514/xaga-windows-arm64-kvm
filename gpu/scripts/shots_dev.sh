#!/system/bin/sh
# shots.sh <名字> —— 设备内直接连 QEMU monitor 截图（绕过 adb forward）
BB=/data/adb/ksu/bin/busybox
N="${1:-shot}"
OUT=/data/local/tmp/vm/${N}.ppm
rm -f "$OUT"
(echo "screendump $OUT"; sleep 3) | $BB nc 127.0.0.1 4444 >/dev/null 2>&1
sleep 1
if [ -f "$OUT" ]; then
  echo "OK $OUT $(stat -c %s $OUT)"
  chmod 666 "$OUT"
else
  echo "FAIL no $OUT"
fi
