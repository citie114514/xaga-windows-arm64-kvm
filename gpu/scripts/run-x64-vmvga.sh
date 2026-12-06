#!/system/bin/sh
# ============================================================================
#  run-x64-vmvga.sh —— 路线 A：TCG x86_64 + vmvga（宿主侧 DXVK）
#
#  用法（设备上，需 root）:
#      su -c 'sh /data/local/tmp/run-x64-vmvga.sh [磁盘路径]'
#
#  默认磁盘: /data/media/0/DroidVM/x64.vhdx
#
#  前置:
#      /data/local/tmp/qemu-x86/            bionic QEMU（build-qemu-bionic-vmvga.sh 产出）
#      /data/local/tmp/qemu-x86/dxvk/       bionic DXVK（build-dxvk-android.sh 产出）
#      /data/local/tmp/qemu-x86/icd/panvk.json   PanVK ICD
#
#  ⚠️ 这条路不需要 /dev/kvm —— 走 TCG。所以没有 NoGZ 补丁也能跑。
#  ⚠️ 只适用于 x86 guest（Win7 / Vista / XP）。ARM64 Windows 请走 virtio-gpu 路线。
# ============================================================================

QROOT=/data/local/tmp/qemu-x86
Q=$QROOT/qemu-system-x86_64
DISK=${1:-/data/media/0/DroidVM/x64.vhdx}
LOG=/data/local/tmp/x64-vmvga.log
SER=/data/local/tmp/x64-vmvga-serial.log
VNC_PORT=5901
VNC_DISP=1

die() { echo "❌ $*"; exit 1; }

echo "=== 0) 前置检查 ==="
[ -x "$Q" ]      || die "找不到 QEMU: $Q（先跑 build-qemu-bionic-vmvga.sh 并推送）"
[ -f "$DISK" ]   || die "找不到磁盘: $DISK"
[ -d "$QROOT/dxvk" ] || die "找不到 DXVK 目录: $QROOT/dxvk"
echo "  QEMU : $Q"
echo "  磁盘 : $DISK ($(ls -lh "$DISK" 2>/dev/null | awk '{print $5}'))"

# ---------- 1. 环境变量 ----------
# VK_ICD_FILENAMES 指向 PanVK（bionic），不是厂商 Mali —— 后者不能导出 dma-buf
# 但 vmvga 不需要导出，用厂商驱动理论上也行；PanVK 是我们验证过 41/41 的那份
if [ -f "$QROOT/icd/panvk.json" ]; then
    export VK_ICD_FILENAMES="$QROOT/icd/panvk.json"
    echo "  ICD  : PanVK ($QROOT/icd/panvk.json)"
else
    echo "  ICD  : 未配置 PanVK，将用系统默认（可能是厂商 Mali）"
fi

# DXVK 需要能 dlopen 到 .so
export LD_LIBRARY_PATH="$QROOT/dxvk:$QROOT/lib:/system/lib64:${LD_LIBRARY_PATH:-}"

# vmvga 的 headless WSI：自建 swapchain，不依赖系统 compositor
export MESA_VK_WSI_HEADLESS_SWAPCHAIN=1

# DXVK 日志（调试时改成 info）
export DXVK_LOG_LEVEL=${DXVK_LOG_LEVEL:-info}
export DXVK_LOG_PATH=$QROOT/dxvk-logs

mkdir -p "$DXVK_LOG_PATH" 2>/dev/null

# ---------- 2. 清理旧实例 ----------
echo "=== 1) 清理旧实例 ==="
pkill -f qemu-system-x86_64 2>/dev/null
sleep 1

# ---------- 3. 等端口 ----------
echo "=== 2) 等待端口 $VNC_PORT 空闲 ==="
for i in $(seq 1 20); do
    if ! netstat -tln 2>/dev/null | grep -q ":$VNC_PORT "; then
        echo "  $VNC_PORT 空闲"
        break
    fi
    sleep 1
done

# ---------- 4. 启动 ----------
echo "=== 3) 启动 QEMU ==="
rm -f "$LOG" "$SER"

set -- \
  -name x64-vmvga \
  -L "$QROOT" \
  -accel tcg,thread=multi,split-wx=off \
  -machine pc-q35-11.2 \
  -cpu max \
  -smp 4,sockets=1,cores=4,threads=1 \
  -m 2048 \
  -drive file="$DISK",if=none,id=disk0,format=vhdx,cache=unsafe \
  -device ide-hd,drive=disk0,bus=ide.0 \
  -netdev user,id=net0 \
  -device virtio-net-pci,netdev=net0 \
  -device qemu-xhci \
  -device usb-tablet -device usb-kbd \
  -vga vmware-svga,vgamem_mb=128,dxvk=on \
  -serial file:"$SER" \
  -vnc 127.0.0.1:$VNC_DISP,lossy=on \
  -display none -nodefaults

echo "  参数:"
printf '    %s\n' "$@"

nohup "$Q" "$@" > "$LOG" 2>&1 &
PID=$!
echo "  pid=$PID"
sleep 6

# ---------- 5. 核对 ----------
echo "=== 4) 核对 ==="
if ! kill -0 "$PID" 2>/dev/null; then
    echo "  ❌ QEMU 已退出"
    echo "  --- 日志 ---"
    cat "$LOG"
    exit 1
fi

ACTUAL=$(netstat -tln 2>/dev/null | grep "127.0.0.1:" | grep -oE ":59[0-9][0-9] " | tr -d ' :' | head -1)
echo "  QEMU 监听: ${ACTUAL:-未检测到}"

# DXVK 是否起来了 —— 这是路线 A 的核心判据
echo "=== 5) DXVK 状态 ==="
if grep -qE 'VMVGA-D3D9-DXVK result=OK|VMVGA-D3D11-DXVK result=OK' "$LOG" 2>/dev/null; then
    echo "  ✅ DXVK 初始化成功"
elif grep -q 'DXVK initialization failed' "$LOG" 2>/dev/null; then
    echo "  ❌ DXVK 初始化失败："
    grep -A5 'DXVK initialization failed' "$LOG" | head -20 | sed 's/^/     /'
elif grep -q 'VMVGA-NEGOTIATE' "$LOG" 2>/dev/null; then
    echo "  ⚠️  有 SVGA 协商但未见 DXVK 结果行："
    grep 'VMVGA-NEGOTIATE' "$LOG" | head -3 | sed 's/^/     /'
else
    echo "  （还没到 3D 初始化阶段，guest 可能还在引导）"
fi

echo
echo "=== 启动完成 ==="
echo "接下来（在 PC 上）："
echo "  adb forward tcp:$VNC_PORT tcp:$VNC_PORT"
echo "  VNC 客户端连 127.0.0.1:$VNC_PORT"
echo
echo "看 DXVK 日志："
echo "  adb shell su -c 'ls $DXVK_LOG_PATH; cat $DXVK_LOG_PATH/*.log'"
