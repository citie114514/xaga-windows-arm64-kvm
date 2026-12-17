#!/system/bin/sh
# kvm-vhdx.sh —— 直挂未压缩 vhdx（绕开压缩 qcow2 的解压瓶颈）
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
IMG=${1:-$V/woa11src.vhdx}
FMT=${2:-vhdx}
for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 4
rm -f $V/v.log $V/v-qemu.log $V/vars-v.fd
cp $V/vars-vgpu.fd $V/vars-v.fd
export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1
setsid /system/bin/taskset f0 $Q \
  -name vhdx -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-v.fd \
  -drive file=$IMG,if=none,id=nv0,format=$FMT,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -netdev user,id=n0,hostfwd=tcp::13389-:3389 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device qemu-xhci,id=xhci -device usb-tablet -device usb-kbd \
  -device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on \
  -serial file:$V/v.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/v-qemu.log 2>&1 &
sleep 12
PID=$(pidof qemu-system-aarch64 | cut -d' ' -f1)
echo "pid=$PID started=$(date +%H:%M:%S) img=$(basename $IMG) fmt=$FMT"
echo "--- qemu stderr（挂载是否成功看这里）:"
head -5 $V/v-qemu.log
echo "--- 启动项:"
strings $V/v.log 2>/dev/null | grep -E "BdsDxe|Boot000" | tail -2
