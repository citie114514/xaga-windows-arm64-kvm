#!/bin/bash
# build-in-wsl.sh —— 在 WSL 里交叉编译 udmabuf.ko
#
# 环境：WSL2 Ubuntu + aarch64-linux-gnu-gcc
# 内核源码：upstream 5.10.247（与 Pandora 内核版本完全一致）
# 配置：Pandora 的 kernel.config
#
# 关键点：
#   1. 用 GCC 而非 clang（Pandora 用 clang 12，CFI 可能不兼容，先试 GCC）
#   2. 编译后用脚本注入正确的 CRC（Pandora 内核的，不是 upstream 的）
#   3. vermagic 检查已被关闭，所以 vermagic 不匹配没关系

set -e

KSRC="${KSRC:-$HOME/ksrc/linux-5.10.247}"
OUT="${OUT:-$HOME/udmabuf-out}"
MODDIR="$OUT/module"
WINBASE="/mnt/c/Users/Administrator/Documents/deepseek-harness/default-workspace"

echo "=========================================="
echo " 在 WSL 里编译 udmabuf.ko"
echo "=========================================="
echo " 源码: $KSRC"
echo " 输出: $OUT"
echo ""

[ -f "$KSRC/Makefile" ] || { echo "错误: 源码不完整"; exit 1; }

mkdir -p "$OUT" "$MODDIR"

# ---------- 配置 ----------
echo "--- 步骤 1: 应用 Pandora 配置 ---"
PANDORA_CFG="$WINBASE/pandora-kernel/kernel.config"
if [ -f "$PANDORA_CFG" ]; then
  cp "$PANDORA_CFG" "$KSRC/.config"
  echo "已应用 Pandora kernel.config"
else
  echo "警告: 找不到 Pandora config，用 defconfig"
fi

cd "$KSRC"

export ARCH=arm64
export CROSS_COMPILE=aarch64-linux-gnu-

echo "--- 步骤 2: olddefconfig ---"
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- olddefconfig 2>&1 | tail -8

# 强制确保 MODVERSIONS 开启（否则不会生成 __versions 段）
if ! grep -q "^CONFIG_MODVERSIONS=y" .config; then
  echo "强制开启 CONFIG_MODVERSIONS"
  echo "CONFIG_MODVERSIONS=y" >> .config
fi

echo "--- 步骤 3: modules_prepare ---"
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- modules_prepare -j$(nproc) 2>&1 | tail -12

[ -f "$KSRC/include/generated/autoconf.h" ] || {
  echo "错误: 没有生成 autoconf.h"; exit 1
}
echo "modules_prepare 完成"

# ---------- 模块源码 ----------
echo "--- 步骤 4: 准备模块源码 ---"
cat > "$MODDIR/Makefile" <<'EOF'
obj-m := udmabuf.o
EOF

# 优先用改好的版本（去掉未导出符号）
PATCHED="$WINBASE/udmabuf-build/udmabuf-patched.c"
if [ -f "$PATCHED" ]; then
  cp "$PATCHED" "$MODDIR/udmabuf.c"
  echo "用改好的 udmabuf-patched.c"
else
  cp "$KSRC/drivers/dma-buf/udmabuf.c" "$MODDIR/udmabuf.c"
  echo "用源码树原始的 udmabuf.c"
fi

# ---------- 编译 ----------
echo "--- 步骤 5: 编译 ---"
make -C "$KSRC" M="$MODDIR" ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- \
     KBUILD_MODPOST_WARN=1 modules -j$(nproc) 2>&1 | tail -25

if [ ! -f "$MODDIR/udmabuf.ko" ]; then
  echo ""
  echo "!!! 编译失败 !!!"
  exit 1
fi

echo ""
echo "=========================================="
echo " 编译成功"
echo "=========================================="
ls -la "$MODDIR/udmabuf.ko"
file "$MODDIR/udmabuf.ko" 2>/dev/null || true

# ---------- 复制回 Windows ----------
echo ""
echo "--- 步骤 6: 复制回 Windows ---"
mkdir -p "$WINBASE/udmabuf-build/out"
cp "$MODDIR/udmabuf.ko" "$WINBASE/udmabuf-build/out/udmabuf.ko"
echo "已复制到 $WINBASE/udmabuf-build/out/udmabuf.ko"

echo ""
echo "--- __versions 段内容 ---"
llvm-readelf -p __versions "$MODDIR/udmabuf.ko" 2>/dev/null | head -20 || \
  readelf -x __versions "$MODDIR/udmabuf.ko" 2>/dev/null | head -20 || \
  echo "(readelf 不可用)"
