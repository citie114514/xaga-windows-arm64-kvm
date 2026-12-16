#!/system/bin/sh
# woa11_bios_gpu.sh —— pi 的成功配置：-bios 标准 AAVMF(2MB) + virtio-gpu-pci
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/woa11.qcow2}
FW=$D/fw/QEMU_EFI_STD.fd

for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 3
rm -f $V/win-serial.log $V/kvm.log

export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1

setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -bios "$FW" \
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
echo "qemu_pid=$PID  fw=QEMU_EFI_STD.fd(-bios 2MB)"
echo "--- 固件大小: $(stat -c %s $FW 2>/dev/null)"
tr '\0' ' ' < /proc/$PID/cmdline | grep -o -E "virtio-gpu[a-z-]*|ramfb"
echo "--- serial:"
strings $V/win-serial.log 2>/dev/null | head -3
