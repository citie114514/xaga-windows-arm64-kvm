#!/system/bin/sh
# boot-win-fixboot.sh <disk.qcow2|raw> [fmt] —— WinPE(ISO) + 目标盘（NVMe）+ ramfb
# 目的：在 WinPE 里用 bcdboot 给目标盘重建 UEFI 引导（不用 hivexsh 改 BCD）
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/win11restored.qcow2}
FMT=${2:-qcow2}
ISO=$V/win11.iso

for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 2
rm -f $V/win-serial.log $V/kvm.log $V/vars-fix.fd
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-fix.fd

echo "disk=$(stat -c %s $DISK 2>/dev/null || echo 0) fmt=$FMT iso=$(stat -c %s $ISO 2>/dev/null || echo 0)"

export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1

setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-fix.fd \
  -drive file="$DISK",if=none,id=nv0,format=$FMT,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -device qemu-xhci,id=xhci \
  -drive file="$ISO",if=none,id=cd0,media=cdrom,readonly=on,format=raw \
  -device usb-storage,drive=cd0 \
  -device usb-tablet -device usb-kbd \
  -device ramfb \
  -serial file:$V/win-serial.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/kvm.log 2>&1 &

sleep 8
echo "qemu_pid=$(pidof qemu-system-aarch64)"
head -5 $V/kvm.log 2>/dev/null
