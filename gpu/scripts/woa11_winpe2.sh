#!/system/bin/sh
# woa11_winpe2.sh —— WinPE 启动 + 设备内自动 spam 空格抢 "Press any key"
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
BB=/data/adb/ksu/bin/busybox
Q=$D/bin/qemu-system-aarch64
DISK=${1:-$V/woa11.qcow2}
ISO=$V/win11.iso

for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 3
rm -f $V/win-serial.log $V/kvm.log $V/vars-pe2.fd
cp $D/fw/AAVMF_VARS_64M.fd $V/vars-pe2.fd

export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1

setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-pe2.fd \
  -drive file="$DISK",if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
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

# 立刻开始 spam（monitor 一起来就按）
n=0
for i in $(seq 1 300); do
  (echo "sendkey spc"; sleep 0.05) | $BB nc 127.0.0.1 4444 >/dev/null 2>&1 && n=$((n+1))
  sleep 0.15
  # 看到串口出现 Setup 特征就停
  if [ $((i % 20)) -eq 0 ]; then
    if strings $V/win-serial.log 2>/dev/null | grep -q "Windows Setup\|Press any key"; then :; fi
  fi
done
echo "spam done, successful nc rounds=$n"
echo "qemu_pid=$(pidof qemu-system-aarch64)"
strings $V/win-serial.log 2>/dev/null | tail -4
