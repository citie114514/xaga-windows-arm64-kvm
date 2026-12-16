#!/system/bin/sh
# woa11_nogpu.sh —— 不挂任何 GPU 设备，判别卡点是否在显示驱动
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/woa11.qcow2}

for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 2
rm -f $V/win-serial.log $V/kvm.log
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-nogpu.fd

export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1

setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-nogpu.fd \
  -drive file="$DISK",if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -device qemu-xhci,id=xhci \
  -device usb-tablet -device usb-kbd \
  -serial file:$V/win-serial.log \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/kvm.log 2>&1 &

sleep 8
echo "qemu_pid=$(pidof qemu-system-aarch64) (NO GPU DEVICE)"
