#!/usr/bin/env bash
# ============================================================================
#  build-venus-server.sh —— 编 virglrenderer + Venus（宿主侧 render server）
#
#  用法:
#      source gpu/build/env.sh
#      bash gpu/build/build-venus-server.sh
#
#  这是路线 B（KVM ARM64）的宿主侧组件。guest 的 Vulkan 调用经 vtest socket
#  送到这里，由它 dlopen PanVK（bionic）在真 GPU 上执行。
#
#  三份必打补丁（见 gpu/patches/README.md）:
#      0001 AHB 分配器      —— Android 无 /dev/dri，minigbm 不存在
#      0002 device destroy  —— 上游 mutex 顺序 bug，bionic FORTIFY 下必崩
#      0003 vtest coherency —— 这个是 guest 侧 ICD 的修改，不在这里编
#
#  产出:
#      virgl_test_server       （宿主侧，bionic）
#      virgl_render_server     （venus 强制独立进程，bionic）
#      libvirglrenderer.so
# ============================================================================

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GPU_DIR="$(cd "$HERE/.." && pwd)"
: "${BUILD_DIR:?请先 source gpu/build/env.sh}"

VR_SRC="${VR_SRC:-$BUILD_DIR/src/virglrenderer}"
VR_VER="${VR_VER:-virglrenderer-1.3.0}"
OUT="${OUT:-$BUILD_DIR/venus}"

echo "============================================================"
echo " virglrenderer + Venus (bionic)"
echo "============================================================"
echo " VR_SRC = $VR_SRC"
echo " OUT    = $OUT"
echo

mkdir -p "$BUILD_DIR/src" "$OUT"

# ---------- 1. 取源码 ----------
if [ ! -d "$VR_SRC" ]; then
    echo "[1] clone virglrenderer $VR_VER"
    git clone --depth 1 --branch "$VR_VER" \
        https://gitlab.freedesktop.org/virgl/virglrenderer.git "$VR_SRC"
else
    echo "[1] virglrenderer 源码已存在"
fi

# ---------- 2. 打补丁 ----------
echo "[2] 检查补丁"
PATCH_DIR="$GPU_DIR/patches"
APPLIED=0
for p in "$PATCH_DIR"/000[12]-*.patch; do
    [ -f "$p" ] || continue
    echo "    $p"
    if ( cd "$VR_SRC" && git apply --check "$p" 2>/dev/null ); then
        ( cd "$VR_SRC" && git apply "$p" )
        echo "      ✅ 已应用"
        APPLIED=$((APPLIED+1))
    elif ( cd "$VR_SRC" && git apply --reverse --check "$p" 2>/dev/null ); then
        echo "      （已应用过，跳过）"
    else
        echo "      ⚠️ 无法应用（可能基线不匹配），需人工检查"
    fi
done
if [ "$APPLIED" -eq 0 ]; then
    echo
    echo "  ⚠️ 没有应用任何补丁。"
    echo "     如果是首次构建，请先从上游取得 0001/0002 两份补丁正文（见 patches/README.md）。"
    echo "     不打的后果："
    echo "       缺 0001 → vkr: minigbm_allocation is not enabled → FORTIFY abort"
    echo "       缺 0002 → pthread_mutex_lock called on a destroyed mutex"
    echo
    echo "     继续构建也可以，但运行时会撞上面两个错。5 秒后继续…"
    sleep 5
fi

# ---------- 3. 交叉文件 ----------
echo "[3] 生成 NDK 交叉文件"
CROSS="$BUILD_DIR/android-aarch64-vr.ini"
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
EOF

# ---------- 4. 配置 ----------
echo "[4] meson setup（venus + render-server-worker=thread）"
BUILDDIR="$VR_SRC/build.android"
( cd "$VR_SRC" && meson setup build.android \
    --cross-file="$CROSS" \
    --buildtype=release \
    --prefix="$OUT" \
    -Dvenus=true \
    -Dvulkan-dload=true \
    -Drender-server-worker=thread \
    -Dvideo=false \
)

# ---------- 5. 编译 ----------
echo "[5] ninja"
( cd "$VR_SRC" && ninja -C build.android -j"$(nproc 2>/dev/null || echo 4)" )

# ---------- 6. 收集 ----------
echo "[6] 收集产物"
find "$VR_SRC/build.android" -maxdepth 3 -type f \
    \( -name 'virgl_test_server' -o -name 'virgl_render_server' -o -name 'libvirglrenderer.so*' \) \
    -exec cp -v {} "$OUT/" \;

# ---------- 7. 校验 ----------
echo
echo "============================================================"
echo " 校验"
echo "============================================================"
for f in virgl_test_server virgl_render_server; do
    if [ -x "$OUT/$f" ]; then
        printf '%-25s ✅  ' "$f"
        if command -v strings >/dev/null 2>&1; then
            strings "$OUT/$f" | grep -qE 'libc\.so$' && echo "bionic" || echo "?"
        fi
    else
        printf '%-25s ❌ 缺失\n' "$f"
    fi
done

echo
echo "venus 是否编进去了:"
if command -v strings >/dev/null 2>&1 && [ -x "$OUT/virgl_test_server" ]; then
    strings "$OUT/virgl_test_server" | grep -c 'venus' | sed 's/^/    venus 相关字符串: /'
fi

echo
echo "下一步（设备上）:"
echo "  adb push $OUT /data/local/tmp/venus/"
echo "  # 启动宿主 render server（需有 /dev/mali0 权限的进程）"
echo "  VK_ICD_FILENAMES=/data/local/tmp/gpu/panvk.json \\"
echo "    /data/local/tmp/venus/virgl_test_server --venus --no-virgl \\"
echo "    --socket-path=/data/local/tmp/venus.sock"
