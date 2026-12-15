#!/system/bin/sh
# woa11_watch.sh <qcow2> —— 启动 QEMU 并每 60s 截图 + 记录 serial/IO，供 adb 掉线后回看
# 用法: su -c "sh /data/local/tmp/woa11_watch.sh [qcow2路径] [总分钟数]"
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
BB=/data/adb/ksu/bin/busybox
DISK=${1:-$V/woa11.qcow2}
MINUTES=${2:-40}
LOGD=$V/watch
mkdir -p "$LOGD"
rm -f "$LOGD"/*.ppm "$LOGD"/*.txt 2>/dev/null

# 启动（复用 woa11_verify.sh 的参数）
sh /data/local/tmp/woa11_verify.sh "$DISK" qcow2 ramfb > "$LOGD/boot.txt" 2>&1
sleep 6
PID=$(pidof qemu-system-aarch64)
echo "pid=$PID start=$(date +%H:%M:%S)" >> "$LOGD/timeline.txt"
[ -z "$PID" ] && { echo "NO QEMU" >> "$LOGD/timeline.txt"; exit 1; }

i=0
END=$((MINUTES*60))
T=0
while [ $T -lt $END ]; do
  sleep 60
  T=$((T+60))
  i=$((i+1))
  # serial 大小 + IO + 时间
  SS=$(stat -c %s $V/win-serial.log 2>/dev/null || echo 0)
  RD=$(grep -E "^read_bytes" /proc/$PID/io 2>/dev/null | awk '{print $2}')
  UT=$(awk '{print $14}' /proc/$PID/stat 2>/dev/null)
  NBM=$(printf "%02d" $i)
  echo "t=${T}s serial=$SS read=$RD utime=$UT at=$(date +%H:%M:%S)" >> "$LOGD/timeline.txt"
  # 每 2 分钟截一张，避免占空间
  if [ $((i % 2)) -eq 0 ]; then
    PPM=$LOGD/f${NBM}.ppm
    (echo "screendump $PPM"; sleep 3) | $BB nc 127.0.0.1 4444 >/dev/null 2>&1
    if [ -f "$PPM" ]; then
      chmod 666 "$PPM"
      # tiny 缩略: size + 平均亮度
      N=$(stat -c %s "$PPM")
      echo "   shot $PPM size=$N" >> "$LOGD/timeline.txt"
    else
      echo "   shot FAIL $PPM" >> "$LOGD/timeline.txt"
    fi
  fi
  # QEMU 死了就退出
  kill -0 $PID 2>/dev/null || { echo "qemu exited at t=${T}s" >> "$LOGD/timeline.txt"; break; }
done
echo "watch done, files: $(ls $LOGD | wc -l)" >> "$LOGD/timeline.txt"
chmod -R 666 "$LOGD" 2>/dev/null
echo "watch finished"
