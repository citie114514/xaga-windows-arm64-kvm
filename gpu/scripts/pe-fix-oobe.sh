#!/system/bin/sh
# pe-fix-oobe.sh —— WinPE 里把镜像状态改回 OOBE 进行中（ImageState=UNDEPLOYABLE + OOBEInProgress=1）
# 目标盘：woa11base.qcow2（可写，不用 snapshot，否则改动落不下）
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
BB=/data/adb/ksu/bin/busybox
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/woa11base.qcow2}
ISO=$V/win11.iso
FIX=$V/fix.img
for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 3
rm -f $V/pe-fix.log $V/pe-fix-qemu.log $V/vars-fix.fd
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-fix.fd
export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1
setsid /system/bin/taskset f0 $Q \
  -name pfix -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-fix.fd \
  -drive file=$DISK,if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0,bootindex=1 \
  -device qemu-xhci,id=xhci \
  -drive file=$ISO,if=none,id=cd0,media=cdrom,readonly=on,format=raw \
  -device usb-storage,drive=cd0,bootindex=0 \
  -drive file=$FIX,if=none,id=fix,format=raw \
  -device usb-storage,drive=fix \
  -device usb-tablet -device usb-kbd \
  -device ramfb \
  -boot order=d \
  -serial file:$V/pe-fix.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/pe-fix-qemu.log 2>&1 &
n=0
for i in $(seq 1 320); do
  (echo "sendkey spc"; sleep 0.05) | $BB nc 127.0.0.1 4444 >/dev/null 2>&1 && n=$((n+1))
  sleep 0.14
done
echo "spam rounds=$n  pid=$(pidof qemu-system-aarch64)"
strings $V/pe-fix.log 2>/dev/null | tail -3
