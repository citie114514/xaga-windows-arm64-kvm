#!/system/bin/sh
# kvm-base.sh —— 用干净基准 woa11base.qcow2 启动（文档确认的进桌面配置）
# 不 kill，跑满 30 分钟
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
IMG=${1:-$V/woa11base.qcow2}
for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 4
rm -f $V/vars-b.fd $V/b.log $V/b-qemu.log
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-b.fd   # 全新模板：新镜像 GUID 不同，旧 Boot0008 会失效
export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1
setsid /system/bin/taskset f0 $Q \
  -name base -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-b.fd \
  -drive file=$IMG,if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -netdev user,id=n0,hostfwd=tcp::13389-:3389 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device qemu-xhci,id=xhci -device usb-tablet -device usb-kbd \
  -device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on \
  -serial file:$V/b.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/b-qemu.log 2>&1 &
sleep 15
PID=$(pidof qemu-system-aarch64 | cut -d' ' -f1)
echo "pid=$PID started=$(date +%H:%M:%S) img=$(basename $IMG)"
tr '\0' ' ' < /proc/$PID/cmdline | grep -o -E "virtio-gpu[a-z-]*|ramfb"
echo "--- 启动项:"; strings $V/b.log | grep -E "Boot000|BdsDxe" | tail -2
echo "--- qemu err:"; head -3 $V/b-qemu.log
