#!/usr/bin/env bash
# ============================================================================
#  env.sh —— 两条路线的交叉编译环境统一入口
#
#  用法:  source gpu/build/env.sh
#
#  本机现状（2026-12-06）: 未安装 NDK。装好后把 NDK_ROOT 指过去即可。
# ============================================================================

set -u

# ---------- NDK ----------
# 优先级: 环境变量 NDK_ROOT > 常见安装位置
if [ -z "${NDK_ROOT:-}" ]; then
    for c in \
        /d/android-ndk-r* \
        /c/android-ndk-r* \
        "$HOME/AppData/Local/Android/Sdk/ndk"/* \
        /c/Android/Sdk/ndk/* \
        /d/Android/Sdk/ndk/* \
        /opt/android-ndk* ; do
        [ -d "$c" ] && { NDK_ROOT=$c; break; }
    done
fi

if [ -z "${NDK_ROOT:-}" ] || [ ! -d "${NDK_ROOT:-}" ]; then
    echo "❌ 找不到 NDK。请设置 NDK_ROOT 或安装 Android NDK r26+：" >&2
    echo "     export NDK_ROOT=/path/to/android-ndk-r27" >&2
    if [ "${BASH_SOURCE[0]:-$0}" != "$0" ]; then return 1; else exit 1; fi
fi
export NDK_ROOT
echo "NDK_ROOT = $NDK_ROOT"

# ---------- API level ----------
# 29 = Android 10，是 PanVK kbase 的最低要求（panvk-kbase-android 的 minApi）
export ANDROID_API=${ANDROID_API:-29}

# ---------- 工具链 ----------
HOST_TAG=windows-x86_64
case "$(uname -s)" in
    Linux*)  HOST_TAG=linux-x86_64 ;;
    Darwin*) HOST_TAG=darwin-x86_64 ;;
esac
export TOOLCHAIN="$NDK_ROOT/toolchains/llvm/prebuilt/$HOST_TAG"
if [ ! -d "$TOOLCHAIN" ]; then
    echo "❌ 工具链不存在: $TOOLCHAIN" >&2
    if [ "${BASH_SOURCE[0]:-$0}" != "$0" ]; then return 1; else exit 1; fi
fi
export PATH="$TOOLCHAIN/bin:$PATH"

export CC="$TOOLCHAIN/bin/aarch64-linux-android${ANDROID_API}-clang"
export CXX="$TOOLCHAIN/bin/aarch64-linux-android${ANDROID_API}-clang++"
export AR="$TOOLCHAIN/bin/llvm-ar"
export STRIP="$TOOLCHAIN/bin/llvm-strip"
export RANLIB="$TOOLCHAIN/bin/llvm-ranlib"

# ---------- 构建产物目录 ----------
GPU_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
export GPU_DIR
export BUILD_DIR="${BUILD_DIR:-$GPU_DIR/build-out}"
export PREFIX="${PREFIX:-$BUILD_DIR/prefix}"
mkdir -p "$BUILD_DIR" "$PREFIX"

echo "CC        = $CC"
echo "PREFIX    = $PREFIX"
echo
echo "提示: 交叉编译需要 meson + ninja，Windows 上建议在 WSL2 里跑。"

# ---------- Meson 交叉文件 ----------
write_cross_file() {
    local out="${1:-$BUILD_DIR/android-aarch64.ini}"
    cat > "$out" <<EOF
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
    echo "$out"
}
export -f write_cross_file
