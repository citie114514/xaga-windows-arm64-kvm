#!/usr/bin/env bash
# ============================================================================
#  build-qemu-bionic-vmvga.sh —— 把 QEMU 编成 bionic + 叠加 qemu-vmvga 设备
#
#  用法:
#      source gpu/build/env.sh
#      bash gpu/build/build-qemu-bionic-vmvga.sh
#
#  为什么必须编 bionic（这是路线 A 的前提，别跳过）:
#      vmvga 的渲染链是 QEMU 进程内 dlopen:
#          QEMU → dlopen(libdxvk_*.so) → dlopen(libvulkan.so) → dlopen(ICD)
#      全部同进程。宿主 QEMU 若是 glibc，就 dlopen 不进 bionic 的 Mali/PanVK
#      驱动（Mali 没有 glibc 版），必崩。
#      AtlasVM 之所以能用 glibc QEMU，是因为它配的是 glibc 版 Turnip —— 那条
#      路只认 Adreno，在 Mali 上不存在。
#
#  产出:
#      $BUILD_DIR/qemu/qemu-system-x86_64   （bionic，静态）
#      $BUILD_DIR/qemu/                     （含 pc-bios、keymaps、vgabios）
#
#  前置:
#      - NDK（source gpu/build/env.sh 会找）
#      - meson + ninja（建议在 WSL2 里跑；Windows 原生 meson 配 NDK 也能用）
#      - git、python3
# ============================================================================

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GPU_DIR="$(cd "$HERE/.." && pwd)"
: "${BUILD_DIR:?请先 source gpu/build/env.sh}"

QEMU_VER="${QEMU_VER:-v11.1.1}"
QEMU_SRC="${QEMU_SRC:-$BUILD_DIR/src/qemu}"
VMVGA_SRC="${VMVGA_SRC:-$BUILD_DIR/src/qemu-vmvga}"
OUT="${OUT:-$BUILD_DIR/qemu}"

echo "============================================================"
echo " QEMU bionic + vmvga"
echo "============================================================"
echo " QEMU_VER  = $QEMU_VER"
echo " QEMU_SRC  = $QEMU_SRC"
echo " VMVGA_SRC = $VMVGA_SRC"
echo " OUT       = $OUT"
echo

mkdir -p "$BUILD_DIR/src"

# ---------- 1. 取 QEMU ----------
if [ ! -d "$QEMU_SRC" ]; then
    echo "[1] clone QEMU $QEMU_VER"
    git clone --depth 1 --branch "$QEMU_VER" \
        https://github.com/qemu/qemu.git "$QEMU_SRC"
else
    echo "[1] QEMU 源码已存在，跳过 clone"
fi

# ---------- 2. 取 qemu-vmvga ----------
if [ ! -d "$VMVGA_SRC" ]; then
    echo "[2] clone qemu-vmvga"
    git clone --depth 1 https://github.com/qemus/qemu-vmvga.git "$VMVGA_SRC"
else
    echo "[2] qemu-vmvga 已存在，跳过 clone"
fi

# ---------- 3. 叠加设备代码 ----------
echo "[3] 叠加 vmvga 设备代码"
# qemu-vmvga 的设计就是「覆盖到 QEMU 源码树上」，目录结构对应
VMVGA_FILES=(
    "hw/display/vmware_vga.c"
    "hw/display/vmware_vga_3d.c"
    "hw/display/vmware_vga_dxvk.c"
    "hw/display/vmware_vga_dxvk_wsi.c"
    "hw/display/vmware_vga_vgpu10.c"
    "hw/acpi/host-battery.c"
)
COPIED=0
for f in "${VMVGA_FILES[@]}"; do
    if [ -f "$VMVGA_SRC/$f" ]; then
        mkdir -p "$QEMU_SRC/$(dirname "$f")"
        cp -v "$VMVGA_SRC/$f" "$QEMU_SRC/$f"
        COPIED=$((COPIED+1))
    else
        echo "    ⚠️ 上游没有 $f（可能是可选件）"
    fi
done
echo "    已覆盖 $COPIED 个文件"

# qemu-vmvga 可能还带 meson.build 片段或头文件，一并同步
if [ -d "$VMVGA_SRC/hw" ]; then
    echo "    同步 hw/ 下的其余新增文件"
    ( cd "$VMVGA_SRC" && find hw -type f \( -name '*.c' -o -name '*.h' -o -name 'meson.build' \) -print0 ) \
      | while IFS= read -r -d '' f; do
            mkdir -p "$QEMU_SRC/$(dirname "$f")"
            cp -n "$VMVGA_SRC/$f" "$QEMU_SRC/$f" 2>/dev/null || true
        done
fi

# ---------- 4. 生成 meson 交叉文件 ----------
echo "[4] 生成 NDK 交叉文件"
CROSS="$BUILD_DIR/android-aarch64-qemu.ini"
cat > "$CROSS" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$AR'
strip = '$STRIP'
ranlib = '$RANLIB'
pkgconfig = 'pkg-config'

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[properties]
needs_exe_wrapper = true

[built-in options]
c_args = ['-O2', '-fPIC']
c_link_args = ['-static']
cpp_args = ['-O2', '-fPIC']
cpp_link_args = ['-static']
EOF
echo "    $CROSS"

# ---------- 5. configure ----------
echo "[5] configure（只留 x86_64 + i386 target）"
BUILDDIR="$QEMU_SRC/build-android"
mkdir -p "$BUILDDIR"

# 注意:
#   --disable-system 不能加（我们要 softmmu）
#   --enable-tcg 必须显式开（NDK 下默认可能关）
#   --disable-tools/docs/guest-agent 砍掉不需要的部分，减小体积
( cd "$BUILDDIR" && "$QEMU_SRC/configure" \
    --cross-prefix="" \
    --cross-file="$CROSS" \
    --target-list="x86_64-softmmu,i386-softmmu" \
    --enable-tcg \
    --disable-tcg-interpreter \
    --disable-kvm \
    --disable-docs \
    --disable-tools \
    --disable-guest-agent \
    --disable-werror \
    --enable-vnc \
    --enable-slirp \
    --enable-opengl \
    --enable-virglrenderer \
    --disable-gtk \
    --disable-sdl \
    --prefix="$PREFIX" \
    --static \
)

# ---------- 6. build ----------
echo "[6] ninja -j$(nproc 2>/dev/null || echo 4)"
( cd "$BUILDDIR" && ninja -j"$(nproc 2>/dev/null || echo 4)" )

# ---------- 7. 收集产物 ----------
echo "[7] 收集产物到 $OUT"
mkdir -p "$OUT"
cp -v "$BUILDDIR/qemu-system-x86_64" "$OUT/" 2>/dev/null || true
cp -v "$BUILDDIR/qemu-system-i386"    "$OUT/" 2>/dev/null || true

# pc-bios / keymaps / vgabios 是运行时必需（-L 指向这里）
for d in pc-bios keymaps; do
    [ -d "$BUILDDIR/$d" ] && cp -r "$BUILDDIR/$d" "$OUT/"
done

# ---------- 8. 校验 ----------
echo
echo "============================================================"
echo " 校验"
echo "============================================================"
if [ -x "$OUT/qemu-system-x86_64" ]; then
    ls -la "$OUT/qemu-system-x86_64"
    echo
    echo "libc 判定（必须是 bionic）:"
    if command -v strings >/dev/null 2>&1; then
        strings "$OUT/qemu-system-x86_64" | grep -E '^(ld-linux-aarch64\.so\.1|libc\.so|libc\.so\.6)$' | sort -u | sed 's/^/    /'
    fi
    echo
    echo "vmvga 设备是否编进去了（应能看到 vmvga 相关字符串）:"
    if command -v strings >/dev/null 2>&1; then
        strings "$OUT/qemu-system-x86_64" | grep -cE 'VMVGA-|vmsvga3d_dxvk' | sed 's/^/    命中 /'
    fi
else
    echo "❌ 没产出 qemu-system-x86_64，检查上面的构建日志"
    exit 1
fi

echo
echo "下一步: 推到设备"
echo "  adb push $OUT /data/local/tmp/qemu-x86/"
echo "  然后用 gpu/scripts/run-x64-vmvga.sh 启动"
