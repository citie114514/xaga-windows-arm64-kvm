#!/system/bin/sh
# woa11_virtio_gpu.sh —— 明确用 virtio-gpu-pci 启动（不是 ramfb）
# ramfb = 纯 framebuffer，没有 PCI 设备 → 设备管理器不会有「显示适配器」
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/woa11.qcow2}

for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
for p in $(pgrep -f woa11_watch); do kill -9 $p 2>/dev/null; done
sleep 3
rm -f $V/win-serial.log $V/kvm.log
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-vgpu.fd

export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1

setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-vgpu.fd \
  -drive file="$DISK",if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -netdev user,id=n0,hostfwd=tcp::3389-:3389 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device qemu-xhci,id=xhci \
  -device usb-tablet -device usb-kbd \
  -device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on \
  -serial file:$V/win-serial.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/kvm.log 2>&1 &

sleep 8
PID=$(pidof qemu-system-aarch64)
echo "qemu_pid=$PID"
echo "--- 实际 GPU 参数（必须是 virtio-gpu-pci，不能是 ramfb）:"
tr '\0' ' ' < /proc/$PID/cmdline | grep -o -E "virtio-gpu[a-z-]*|ramfb"
