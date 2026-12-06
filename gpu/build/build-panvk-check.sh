#!/usr/bin/env bash
# ============================================================================
#  build-panvk-check.sh —— 验证 PanVK .so 是 bionic 还是 glibc，能否被设备加载
#
#  用法:  bash gpu/build/build-panvk-check.sh [libvulkan_panfrost.so]
#
#  默认检查 gpu/releases/panvk.so（官方 bionic 版，sha256 62c2b3f9…）。
#
#  这是 G1 闸门的**离线**部分：不需要设备就能判定 libc 类型。
#  设备侧的能力实测用 gpu/scripts/probe-gpu.sh + PanProbe。
# ============================================================================

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
LIB="${1:-$HERE/../releases/panvk.so}"

if [ ! -f "$LIB" ]; then
    echo "❌ 找不到 $LIB" >&2
    echo "   先下载:" >&2
    echo "   curl -L --ssl-no-revoke -o gpu/releases/panvk.so \\" >&2
    echo "     https://github.com/zenithblue-oss/panvk-kbase-android/releases/download/panvk-kbase-v26.3.1/libvulkan_panfrost-android-aarch64.so" >&2
    exit 1
fi

echo "============================================================"
echo " PanVK 检查: $LIB"
echo "============================================================"
ls -la "$LIB"

# ---------- 1. ELF 基本检查 ----------
echo
echo "[1] ELF 头"
MACHINE=$(python -c "import sys;d=open(sys.argv[1],'rb').read(20);print(d[18:20].hex())" "$LIB" 2>/dev/null || echo "")
# ELF e_machine 小端存放: AArch64=183(0xB7) -> 字节 "b700"; x86-64=62(0x3E) -> "3e00"
case "$MACHINE" in
    b700)     echo "    machine = 0xB7 (AArch64) ✅" ;;
    3e00)     echo "    machine = 0x3E (x86-64) ❌ 架构不符" ;;
    "")       echo "    （无法读取 ELF 头）" ;;
    *)        echo "    machine = $MACHINE ⚠️ 非 AArch64" ;;
esac

# ---------- 2. libc 依赖判定（核心） ----------
echo
echo "[2] libc 依赖判定"
if command -v strings >/dev/null 2>&1; then
    NEEDED=$(strings "$LIB" | grep -E '^(ld-linux-aarch64\.so\.1|libc\.so\.6|libc\.so|libm\.so\.6|libm\.so|libdl\.so)$' | sort -u)
else
    NEEDED=$(grep -aoE 'ld-linux-aarch64\.so\.1|libc\.so\.6' "$LIB" 2>/dev/null | sort -u)
fi

if [ -z "$NEEDED" ]; then
    echo "    （未从字符串里找到 SONAME，改用动态段解析）"
    if command -v readelf >/dev/null 2>&1; then
        NEEDED=$(readelf -d "$LIB" 2>/dev/null | grep NEEDED | grep -oE '\[.*\]' | tr -d '[]' | sort -u)
    fi
fi
echo "$NEEDED" | sed 's/^/    /'

LIBC=unknown
if echo "$NEEDED" | grep -q 'ld-linux-aarch64\.so\.1'; then
    LIBC=glibc
elif echo "$NEEDED" | grep -qE '^libc\.so$'; then
    LIBC=bionic
fi

echo
echo "    => $LIBC"

# ---------- 3. 版本串 ----------
echo
echo "[3] 驱动版本串"
if command -v strings >/dev/null 2>&1; then
    strings "$LIB" | grep -oE 'Mesa [0-9]+\.[0-9]+\.[0-9]+-devel[^)]*\)?' | head -3 | sed 's/^/    /'
    strings "$LIB" | grep -oE 'git-[0-9a-f]{8,}' | head -1 | sed 's/^/    /'
fi

# ---------- 4. 结论 ----------
echo
echo "============================================================"
echo " 结论"
echo "============================================================"
case "$LIBC" in
  bionic)
    echo "  ✅ bionic —— 可在 Android 侧被 dlopen"
    echo "     路线 A（vmvga）：可用（QEMU + DXVK 同进程渲染）"
    echo "     路线 B（Venus）：可用（宿主侧 virgl_render_server 的 renderer）"
    ;;
  glibc)
    echo "  ❌ glibc —— 只能跑在 chroot/容器里"
    echo "     路线 A（vmvga）：不可用（Android QEMU dlopen 不进来）"
    echo "     路线 B（Venus）：仅可用于 guest 侧"
    echo
    echo "     注意：DroidDeck 的 PanVK-Mali-G710 / PanVK-Mali-kbase 两个驱动都是"
    echo "     glibc 版（要求 glibc ≥ 2.38），它们只能在 Linux 容器里跑。"
    echo "     要 bionic 版必须用 panvk-kbase-android release 里的"
    echo "     libvulkan_panfrost-android-aarch64.so。"
    ;;
  *)
    echo "  ⚠️  无法判定，需人工确认（可能是静态链接或 strip 过度）"
    ;;
esac
