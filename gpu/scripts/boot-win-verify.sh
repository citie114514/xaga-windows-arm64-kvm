#!/system/bin/sh
# boot-win-verify.sh <disk> [fmt] [gpu: virtio|ramfb] —— 启动验证（serial + VNC 截图）
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/win11restored.qcow2}
FMT=${2:-qcow2}
GPU=${3:-ramfb}

for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 2
rm -f $V/win-serial.log $V/kvm.log
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-verify.fd

if [ "$GPU" = "virtio" ]; then
  GPUARGS="-device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on"
else
  GPUARGS="-device ramfb"
fi

export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1

setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-verify.fd \
  -drive file="$DISK",if=none,id=nv0,format=$FMT,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -netdev user,id=n0,hostfwd=tcp::3389-:3389 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device qemu-xhci,id=xhci \
  -device usb-tablet -device usb-kbd \
  $GPUARGS \
  -serial file:$V/win-serial.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/kvm.log 2>&1 &

sleep 8
echo "qemu_pid=$(pidof qemu-system-aarch64) gpu=$GPU"
head -5 $V/kvm.log 2>/dev/null
