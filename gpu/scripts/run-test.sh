#!/system/bin/sh
# run-test.sh —— 设备侧：下载指定镜像 + 用指定参数启动
# 用法： sh run-test.sh <远程文件名> <本地文件名> <smp> <mem> <highmem:on|off>
set -u
REMOTE="$1"
LOCAL="$2"
SMP="${3:-2}"
MEM="${4:-3072}"
HIGHMEM="${5:-on}"

PC=192.168.31.112:8899
V=/data/local/tmp/vm
Q=/data/local/tmp/qemu-a64
BB=/data/adb/ksu/bin/busybox

for p in $(pidof qemu-system-aarch64); do kill -9 "$p" 2>/dev/null; done
sleep 2

echo "=== 下载 $REMOTE -> $LOCAL ==="
rm -f "$V/$LOCAL"
cd "$V" || exit 1
$BB wget -q -O "$LOCAL" "http://$PC/$REMOTE" || { echo "下载失败"; exit 1; }
SZ=$(stat -c %s "$LOCAL" 2>/dev/null || echo 0)
echo "  大小: $SZ"
if [ "$SZ" -lt 4000000000 ]; then echo "  大小异常，中止"; exit 1; fi

echo "=== 启动 smp=$SMP mem=$MEM highmem=$HIGHMEM ==="
cp $Q/share/edk2-arm-vars.fd $V/vars-t.fd 2>/dev/null
cd $Q || exit 1
export LD_LIBRARY_PATH=/data/local/tmp/venus2:$Q
setsid ./qemu-system-aarch64 \
  -L share \
  -machine virt,highmem=$HIGHMEM \
  -accel kvm -cpu max \
  -smp "$SMP" -m "$MEM" \
  -drive if=pflash,format=raw,readonly=on,file=share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars-t.fd \
  -device ramfb -display none -vnc :2 \
  -drive if=none,file=$V/$LOCAL,format=qcow2,id=hd0,cache=unsafe \
  -device nvme,drive=hd0,serial=nvme0 \
  -no-shutdown \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/t.log 2>&1 &

sleep 6
echo "  qemu_pid=$(pidof qemu-system-aarch64)"
echo "  --- log ---"
head -5 $V/t.log 2>/dev/null