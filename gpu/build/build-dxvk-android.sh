#!/usr/bin/env bash
# ============================================================================
#  build-dxvk-android.sh —— 把 DXVK 编成 bionic（给 vmvga 路线用）
#
#  用法:
#      source gpu/build/env.sh
#      bash gpu/build/build-dxvk-android.sh
#
#  版本策略（重要）:
#      先 2.7，不要先 3.1.1。
#        DXVK 2.7+ : 要 Vulkan 1.3 + VK_KHR_maintenance5
#        DXVK 3.x  : 要 Vulkan 1.4
#      PanVK 报 1.4 但 QEMU 侧判据是 1.3+maintenance5+robustness2，
#      2.7 兼容面更宽，失败时还有 2.0 / 1.10 可退。
#
#  产出（QEMU 侧是 dlopen 加载，换版本通常不用重编 QEMU）:
#      libdxvk_d3d8.so / d3d9 / d3d10core / d3d11 / dxgi
#
#  前置:
#      - NDK
#      - meson + ninja + python3
#      - DXVK 源码（含 submodule: dxbc-spirv 等）
# ============================================================================

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GPU_DIR="$(cd "$HERE/.." && pwd)"
: "${BUILD_DIR:?请先 source gpu/build/env.sh}"

DXVK_VER="${DXVK_VER:-v2.7}"
DXVK_SRC="${DXVK_SRC:-$BUILD_DIR/src/dxvk}"
OUT="${OUT:-$BUILD_DIR/dxvk}"

echo "============================================================"
echo " DXVK bionic"
echo "============================================================"
echo " DXVK_VER = $DXVK_VER"
echo " DXVK_SRC = $DXVK_SRC"
echo " OUT      = $OUT"
echo

mkdir -p "$BUILD_DIR/src" "$OUT"

# ---------- 1. 取源码 ----------
if [ ! -d "$DXVK_SRC" ]; then
    echo "[1] clone DXVK $DXVK_VER（含 submodule，比较大）"
    git clone --recursive --depth 1 --branch "$DXVK_VER" \
        https://github.com/doitsujin/dxvk.git "$DXVK_SRC"
else
    echo "[1] DXVK 源码已存在"
    ( cd "$DXVK_SRC" && git submodule update --init --recursive --depth 1 )
fi

# ---------- 2. 交叉文件 ----------
echo "[2] 生成 NDK 交叉文件"
CROSS="$BUILD_DIR/android-aarch64-dxvk.ini"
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
cpp_args = ['-O2', '-fPIC']
EOF

# ---------- 3. 配置 ----------
echo "[3] meson setup"
BUILDDIR="$DXVK_SRC/build.android"
( cd "$DXVK_SRC" && meson setup build.android \
    --cross-file="$CROSS" \
    --buildtype=release \
    --prefix="$OUT" \
    -Denable_d3d8=true \
    -Denable_d3d9=true \
    -Denable_d3d10=true \
    -Denable_d3d11=true \
)

# ---------- 4. 编译 ----------
echo "[4] ninja"
( cd "$DXVK_SRC" && ninja -C build.android -j"$(nproc 2>/dev/null || echo 4)" )

# ---------- 5. 收集 ----------
echo "[5] 收集 .so"
find "$DXVK_SRC/build.android" -name 'libdxvk_*.so*' -exec cp -v {} "$OUT/" \;

# ---------- 6. 校验 ----------
echo
echo "============================================================"
echo " 校验"
echo "============================================================"
shopt -s nullglob
SO_FILES=("$OUT"/libdxvk_*.so*)
if [ ${#SO_FILES[@]} -eq 0 ]; then
    echo "❌ 没找到产物"
    exit 1
fi
for f in "${SO_FILES[@]}"; do
    printf '%-40s ' "$(basename "$f")"
    if command -v strings >/dev/null 2>&1; then
        LIBC=$(strings "$f" | grep -E '^(ld-linux-aarch64\.so\.1|libc\.so)$' | head -1)
        case "$LIBC" in
            libc.so) echo "bionic ✅" ;;
            ld-linux*) echo "glibc ❌ 编错了" ;;
            *) echo "?" ;;
        esac
    fi
done

echo
echo "下一步: 推到设备，放在 QEMU 能 dlopen 到的路径"
echo "  adb push $OUT /data/local/tmp/qemu-x86/dxvk/"
echo
echo "如果 DXVK 报 'requires a Vulkan 1.3 capable loader' 或缺 maintenance5:"
echo "  换版本重跑，例如: DXVK_VER=v2.0 bash $0"
