#!/system/bin/sh
# kvm-longrun.sh —— 文档确认的进桌面配置，一次跑满 30 分钟不 kill
# 关键：NVRAM 用 vars-vgpu.fd 的副本（含 Boot0008 Windows Boot Manager），不是全新模板
set -u
D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
for p in $(pidof qemu-system-aarch64); do kill -9 $p 2>/dev/null; done
sleep 4
rm -f $V/vars-run.fd $V/run.log $V/run-qemu.log
cp $V/vars-vgpu.fd $V/vars-run.fd
export LD_LIBRARY_PATH=$D/lib:/system/lib64
cd $D/bin || exit 1
setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=$D/fw/AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=$V/vars-run.fd \
  -drive file=$V/woa11.qcow2,if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -netdev user,id=n0,hostfwd=tcp::3389-:3389 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device qemu-xhci,id=xhci -device usb-tablet -device usb-kbd \
  -device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on \
  -serial file:$V/run.log \
  -vnc 0.0.0.0:2,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$V/run-qemu.log 2>&1 &
sleep 12
PID=$(pidof qemu-system-aarch64 | cut -d' ' -f1)
echo "pid=$PID  started=$(date +%H:%M:%S)"
tr '\0' ' ' < /proc/$PID/cmdline | grep -o -E "virtio-gpu[a-z-]*|ramfb"
echo "--- 启动项:"; strings $V/run.log | grep -E "BdsDxe|Boot000" | tail -2
echo "--- 不要 kill，等到 $(date -d '+30 min' +%H:%M 2>/dev/null || echo '30min later')"
