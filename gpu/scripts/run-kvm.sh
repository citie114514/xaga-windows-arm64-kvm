#!/system/bin/sh
# run-kvm.sh —— 完全复现「上次成功」的 DroidVM 启动栈
#
# 依据（仓库内已确认的基线）：
#   docs/03-windows-vm.md  ：盘是 build-windows-vhdx.ps1 做的（bcdboot + 12 驱动 + LabConfig）
#   scripts/phone/boot-win.sh：QEMU 参数原文
#   APK 解出实测          ：QEMU 10.0.2 (40,115,505 B) + edk2-qemu.fd (3,145,728 B) + 23 个 .so
#
# 与我这几天错误配置的差异（全部已修正）：
#   磁盘 virtio-blk-pci（不是 NVMe）
#   直挂 VHDX（format=vhdx，不转 qcow2）
#   固件 edk2-qemu.fd + -bios（不是 edk2-aarch64-code.fd + -drive if=pflash）
#   taskset f0 绑大核（避开 big.LITTLE KVM 竞态）
#   -nodefaults
#   LD_LIBRARY_PATH 含 DroidVM 自己的 lib
#
# 用法： su -c 'sh /data/local/tmp/run-kvm.sh [vhdx路径] [gpu: virtio|ramfb]'
set -u

D=/data/local/tmp/dvm
V=/data/local/tmp/vm
Q=$D/bin/qemu-system-aarch64
FW=$D/fw/edk2-qemu.fd
DISK=${1:-/data/local/tmp/vm/win11.vhdx}
GPU=${2:-virtio}
VNC_DISP=2
MON=4444

echo "=== 0) 前置检查 ==="
[ -x "$Q" ] || { echo "缺 QEMU: $Q"; exit 1; }
[ -f "$FW" ] || { echo "缺固件: $FW"; exit 1; }
[ -f "$DISK" ] || { echo "缺磁盘: $DISK"; exit 1; }
[ -c /dev/kvm ] || { echo "没有 /dev/kvm"; exit 1; }
echo "  QEMU : $($Q -version 2>/dev/null | head -1)"
echo "  固件 : $FW ($(stat -c %s $FW) B)"
echo "  磁盘 : $DISK ($(stat -c %s $DISK 2>/dev/null) B)"
echo "  显示 : $GPU"

echo "=== 1) 清理旧实例 ==="
for p in $(pidof qemu-system-aarch64); do kill -9 "$p" 2>/dev/null; done
sleep 2

export LD_LIBRARY_PATH=$D/lib:/system/lib64

echo "=== 2) 组装参数 ==="
if [ "$GPU" = "ramfb" ]; then
    GPU_ARGS="-device ramfb"
else
    GPU_ARGS="-device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on"
fi

echo "=== 3) 启动（taskset 绑大核）==="
cd $D/bin || exit 1
setsid /system/bin/taskset f0 $Q \
  -name win -L $D/share/qemu \
  -accel kvm -machine virt -cpu host \
  -smp 4,sockets=1,cores=4,threads=1 -m 4096M \
  -bios "$FW" \
  -drive file="$DISK",if=none,id=nv0,format=vhdx,cache=writeback,aio=threads \
  -device virtio-blk-pci,drive=nv0,disable-legacy=on,disable-modern=off,bootindex=1 \
  -netdev user,id=n0 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device virtio-balloon-pci,disable-legacy=on,disable-modern=off \
  -device qemu-xhci,id=xhci \
  -device usb-tablet -device usb-kbd \
  $GPU_ARGS \
  -serial file:$V/win-serial.log \
  -vnc 0.0.0.0:$VNC_DISP,lossy=on \
  -display none -nodefaults \
  -monitor tcp:127.0.0.1:$MON,server=on,wait=off \
  </dev/null >$V/kvm.log 2>&1 &

sleep 8
PID=$(pidof qemu-system-aarch64)
echo "  qemu_pid=$PID"
echo "  --- log ---"
head -10 $V/kvm.log 2>/dev/null
echo "  --- serial ---"
head -5 $V/win-serial.log 2>/dev/null
echo "  --- 监听端口 ---"
netstat -tnl 2>/dev/null | grep -E ":$(($VNC_DISP+5900))|:$MON"
echo
echo "⚠️  首次启动 5~15 分钟，期间会自己重启一两次，**绝对不要 kill**"
echo "   看画面: adb forward tcp:5903 tcp:$((VNC_DISP+5900)) → VNC 连 127.0.0.1:5903"