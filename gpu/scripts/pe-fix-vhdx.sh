#!/system/bin/sh
# pe-fix-vhdx.sh —— WinPE 里改 vhdx 的状态（ImageState=UNDEPLOYABLE + Setup 5 键）
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
BB=/data/adb/ksu/bin/busybox
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/woa11src.vhdx}
FMT=${2:-vhdx}
ISO=$V/win11.iso
for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 4
rm -f $V/pv.log $V/pv-qemu.log $V/vars-pv.fd
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-pv.fd
export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1
setsid /system/bin/taskset f0 $Q \
  -name pv -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-pv.fd \
  -drive file=$DISK,if=none,id=nv0,format=$FMT,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0,bootindex=1 \
  -device qemu-xhci,id=xhci \
  -drive file=$ISO,if=none,id=cd0,media=cdrom,readonly=on,format=raw \
  -device usb-storage,drive=cd0,bootindex=0 \
  -device usb-tablet -device usb-kbd \
  -device ramfb \
  -boot order=d \
  -serial file:$V/pv.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/pv-qemu.log 2>&1 &
n=0
for i in $(seq 1 320); do
  (echo "sendkey spc"; sleep 0.05) | $BB nc 127.0.0.1 4444 >/dev/null 2>&1 && n=$((n+1))
  sleep 0.14
done
echo "spam rounds=$n pid=$(pidof qemu-system-aarch64)"
strings $V/pv.log 2>/dev/null | grep -E "BdsDxe|Boot000" | tail -2
