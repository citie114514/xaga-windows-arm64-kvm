#!/bin/bash
# build-udmabuf.sh —— 交叉编译 udmabuf.ko 并注入正确的 CRC
#
# 背景：
#   xaga 设备（Pandora 内核 5.10.247）缺 CONFIG_UDMABUF，
#   导致 venus 的 blob 无法映射到 KVM guest RAM。
#   本脚本编出 udmabuf.ko 并修正其符号 CRC。
#
# 关键约束（已实测）：
#   - vermagic 检查被关闭 → vermagic 可以写任意值
#   - CRC 检查开着 → 必须用 Pandora 内核的真实 CRC
#   - 内核用 clang 12.0.5 + LTO + CFI 编译，我们只有 clang 18
#     → CFI 兼容性待验证
#
# 用法：
#   bash build-udmabuf.sh <内核源码目录>
#
# 环境变量：
#   NDK          NDK 路径（默认 /d/android-ndk-r27b）
#   PANDORA_CFG  Pandora 的 kernel.config 路径
#   OUT          输出目录

set -u

KSRC="${1:-}"
if [ -z "$KSRC" ] || [ ! -f "$KSRC/Makefile" ]; then
  echo "用法: bash build-udmabuf.sh <内核源码目录>"
  echo "（目录里必须有 Makefile）"
  exit 1
fi

NDK="${NDK:-/d/android-ndk-r27b}"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin"
PANDORA_CFG="${PANDORA_CFG:-/c/Users/Administrator/Documents/deepseek-harness/default-workspace/pandora-kernel/kernel.config}"
OUT="${OUT:-/c/Users/Administrator/Documents/deepseek-harness/default-workspace/udmabuf-build}"
MODDIR="$OUT/module"

echo "=========================================="
echo " 编译 udmabuf.ko"
echo "=========================================="
echo " 内核源码: $KSRC"
echo " 工具链  : $TOOLCHAIN"
echo " 配置    : $PANDORA_CFG"
echo " 输出    : $OUT"
echo ""

# ---------- 检查 ----------
[ -x "$TOOLCHAIN/clang.exe" ] || { echo "找不到 clang: $TOOLCHAIN/clang.exe"; exit 1; }
[ -f "$KSRC/Makefile" ] || { echo "源码不完整: 缺 Makefile"; exit 1; }
[ -d "$KSRC/include" ] || { echo "源码不完整: 缺 include/"; exit 1; }
[ -d "$KSRC/arch/arm64" ] || { echo "源码不完整: 缺 arch/arm64/"; exit 1; }

mkdir -p "$OUT" "$MODDIR"

# ---------- 配置内核 ----------
echo "--- 步骤 1: 应用 Pandora 配置 ---"
if [ -f "$PANDORA_CFG" ]; then
  cp "$PANDORA_CFG" "$KSRC/.config"
  echo "已复制 Pandora kernel.config"
else
  echo "警告: 找不到 $PANDORA_CFG，用源码自带 defconfig"
fi

cd "$KSRC" || exit 1

export PATH="$TOOLCHAIN:$PATH"
export ARCH=arm64
export SUBARCH=arm64
export CROSS_COMPILE=aarch64-linux-gnu-
export LLVM=1
export LLVM_IAS=1

# 内核 Makefile 会找这些
export CC="clang"
export LD="ld.lld"
export AR="llvm-ar"
export NM="llvm-nm"
export OBJCOPY="llvm-objcopy"
export OBJDUMP="llvm-objdump"
export STRIP="llvm-strip"
export READELF="llvm-readelf"

echo "--- 步骤 2: olddefconfig ---"
make ARCH=arm64 LLVM=1 olddefconfig 2>&1 | tail -5 || {
  echo "olddefconfig 失败，尝试 defconfig"
  make ARCH=arm64 LLVM=1 defconfig 2>&1 | tail -3
}

echo "--- 步骤 3: modules_prepare ---"
# 注意：这步会花几分钟
make ARCH=arm64 LLVM=1 modules_prepare -j8 2>&1 | tail -10

if [ ! -f "$KSRC/include/generated/autoconf.h" ]; then
  echo "错误: modules_prepare 没有生成 include/generated/autoconf.h"
  exit 1
fi
echo "modules_prepare 完成"

# ---------- 准备模块目录 ----------
echo "--- 步骤 4: 准备模块源码 ---"
cat > "$MODDIR/Makefile" <<'EOF'
obj-m := udmabuf.o
EOF

cat > "$MODDIR/Kbuild" <<'EOF'
obj-m := udmabuf.o
EOF

# 复制 udmabuf.c（优先用源码树里的，它可能与内核版本匹配）
if [ -f "$KSRC/drivers/dma-buf/udmabuf.c" ]; then
  cp "$KSRC/drivers/dma-buf/udmabuf.c" "$MODDIR/udmabuf.c"
  echo "用源码树自带的 udmabuf.c"
elif [ -f "$OUT/udmabuf.c" ]; then
  cp "$OUT/udmabuf.c" "$MODDIR/udmabuf.c"
  echo "用预先下载的 udmabuf.c"
else
  echo "错误: 找不到 udmabuf.c"
  exit 1
fi

# ---------- 编译 ----------
echo "--- 步骤 5: 编译模块 ---"
make -C "$KSRC" M="$MODDIR" ARCH=arm64 LLVM=1 \
     KBUILD_MODPOST_WARN=1 \
     modules -j8 2>&1 | tail -20

if [ ! -f "$MODDIR/udmabuf.ko" ]; then
  echo ""
  echo "!!! 编译失败，udmabuf.ko 未生成 !!!"
  exit 1
fi

echo ""
echo "编译成功: $MODDIR/udmabuf.ko"
ls -la "$MODDIR/udmabuf.ko"

# ---------- 注入 CRC ----------
echo ""
echo "--- 步骤 6: 检查 CRC ---"
SCRIPTS="/c/Users/citie/xaga-windows-arm64-kvm/gpu/scripts"
python "$SCRIPTS/patch-modversions.py" --dump "$MODDIR/udmabuf.ko" 2>&1 | head -20

echo ""
echo "=========================================="
echo " 下一步"
echo "=========================================="
echo "1. 用 patch-modversions.py 注入正确 CRC："
echo "   python $SCRIPTS/patch-modversions.py $MODDIR/udmabuf.ko crc-table.txt"
echo ""
echo "2. 推送到设备并加载："
echo "   adb push $MODDIR/udmabuf.ko /data/local/tmp/"
echo "   adb shell su -c 'insmod /data/local/tmp/udmabuf.ko'"
echo "   adb shell su -c 'dmesg | tail -5'"
echo ""
echo "3. 验证："
echo "   adb shell su -c 'ls -la /dev/udmabuf'"
