#!/usr/bin/env bash
# ============================================================================
#  build-mali-compat.sh —— 编译 Mali 兼容层（两个 libc 都要）
#
#  用法:
#      bash gpu/build/build-mali-compat.sh
#
#  ⚠️ 为什么两个都要编:
#      guest 是 glibc 环境（Ubuntu chroot），只认 libc.so.6 / libdl.so.2。
#      bionic 版依赖 libdl.so，加载器会报
#          libdl.so: cannot open shared object file
#      然后静默跳过这个层 —— 应用层完全看不出问题，特性还是 false。
#      必须用 VK_LOADER_DEBUG=layer,error 才看得到。
#
#      宿主侧（如果将来 virgl_render_server 要用）才需要 bionic 版。
#
#  前置:
#      - Android NDK（bionic 版）
#      - aarch64-linux-gnu-gcc（glibc 版）: apt install gcc-aarch64-linux-gnu
#      - Vulkan-Headers（上游，NDK 自带版本太老）
#      - SPIRV-Headers
#      - bcdec.h
#      - DroidHost 源码: tools/venus/layer
#
#  产物:
#      gpu/releases/mali-compat/libVkLayer_xaga_mali_compat.so        (bionic)
#      gpu/releases/mali-compat/libVkLayer_xaga_mali_compat_glibc.so  (glibc, guest 用这个)
# ============================================================================

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
GPU_DIR="$(cd "$HERE/.." && pwd)"
WORK="${WORK:-$GPU_DIR/build-out}"
SRC="${SRC:-$WORK/src/mali-compat}"
OUT="${OUT:-$GPU_DIR/releases/mali-compat}"

VK_H="${VK_H:-$WORK/src/Vulkan-Headers/include}"
SPV_H="${SPV_H:-$WORK/src/SPIRV-Headers/include}"
BCDEC="${BCDEC:-$WORK/src/bcdec.h}"

echo "============================================================"
echo " Mali 兼容层"
echo "============================================================"
echo " SRC   = $SRC"
echo " OUT   = $OUT"
echo

# ---------- 1. 取源码 ----------
mkdir -p "$WORK/src"
if [ ! -d "$SRC" ]; then
    echo "[1] 取 DroidHost 的 layer 目录"
    TMPCLONE="$WORK/src/DroidHost"
    if [ ! -d "$TMPCLONE" ]; then
        git clone --depth 1 --filter=blob:none --sparse \
            https://github.com/linuszz/DroidHost.git "$TMPCLONE"
        ( cd "$TMPCLONE" && git sparse-checkout set tools/venus/layer )
    fi
    cp -r "$TMPCLONE/tools/venus/layer" "$SRC"
else
    echo "[1] 源码已存在"
fi

# ---------- 2. 改名与 xaga 适配 ----------
echo "[2] 改名与适配"
sed -i 's/VK_LAYER_DROIDHOST_mali_compat/VK_LAYER_XAGA_mali_compat/g' "$SRC"/*.c "$SRC"/*.h 2>/dev/null || true
sed -i 's/DROIDHOST_MALI_COMPAT/XAGA_MALI_COMPAT/g' "$SRC"/*.c "$SRC"/*.h 2>/dev/null || true
sed -i 's/libVkLayer_droiddeck_mali_compat/libVkLayer_xaga_mali_compat/g' "$SRC"/*.c "$SRC"/*.h 2>/dev/null || true
sed -i 's/droiddeck-mali-compat/xaga-mali-compat/g' "$SRC"/*.c "$SRC"/*.h 2>/dev/null || true

# 进程名：bionic 没有 program_invocation_short_name
if ! grep -q 'process_name(void)' "$SRC/layer.c" 2>/dev/null; then
    python3 - "$SRC/layer.c" <<'PY'
import io, sys
p = sys.argv[1]
s = io.open(p, encoding='utf-8').read()
if 'process_name(void)' not in s:
    helper = '''/* bionic 没有 glibc 的 program_invocation_short_name，用 /proc/self/comm 取进程名。 */
static const char *process_name(void)
{
    static char name[64];
    static bool loaded = false;
    if (!loaded) {
        loaded = true;
        FILE *f = fopen("/proc/self/comm", "r");
        if (f) {
            if (fgets(name, sizeof(name), f)) {
                size_t n = strlen(name);
                if (n && name[n - 1] == '\\n') name[n - 1] = '\\0';
            }
            fclose(f);
        }
        if (!name[0]) strcpy(name, "unknown");
    }
    return name;
}

static bool wanted(void)'''
    s = s.replace('static bool wanted(void)', helper, 1)
    s = s.replace('strcmp(program_invocation_short_name, "gamescope")',
                  'strcmp(process_name(), "gamescope")')
    io.open(p, 'w', encoding='utf-8').write(s)
    print("    process_name() 已加入")
PY
fi

# ---------- 3. 依赖 ----------
echo "[3] 检查依赖头"
[ -f "$BCDEC" ] || { echo "  ❌ 缺 bcdec.h: $BCDEC"; echo "     下载: curl -sL -o $BCDEC https://raw.githubusercontent.com/iOrange/bcdec/main/bcdec.h"; exit 1; }
cp "$BCDEC" "$SRC/bcdec.h"
[ -d "$VK_H" ]  || { echo "  ❌ 缺 Vulkan-Headers: $VK_H"; exit 1; }
[ -d "$SPV_H" ] || { echo "  ❌ 缺 SPIRV-Headers: $SPV_H"; exit 1; }
echo "    OK"

mkdir -p "$OUT"
SOURCES="layer pipeline spirv bc draw trace"

# ---------- 4. glibc 版（guest 用这个）----------
echo "[4] 编译 glibc 版（aarch64-linux-gnu-gcc）"
if command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
    CC_G=aarch64-linux-gnu-gcc
    FAIL=0
    for f in $SOURCES; do
        printf "    %-12s " "$f.c"
        if $CC_G -c -O2 -fPIC -Wall -I"$SRC" -I"$VK_H" -I"$SPV_H" \
             "$SRC/$f.c" -o "/tmp/xg_$f.o" 2>"/tmp/xg_$f.err"; then
            echo OK
        else
            echo FAIL; FAIL=1; head -4 "/tmp/xg_$f.err" | sed 's/^/        /'
        fi
    done
    if [ $FAIL -eq 0 ]; then
        $CC_G -shared -o "$OUT/libVkLayer_xaga_mali_compat_glibc.so" /tmp/xg_*.o -ldl \
            -Wl,-soname,libVkLayer_xaga_mali_compat.so
        echo "    ✅ $OUT/libVkLayer_xaga_mali_compat_glibc.so"
    fi
else
    echo "    ⚠️  没有 aarch64-linux-gnu-gcc，跳过（apt install gcc-aarch64-linux-gnu）"
fi

# ---------- 5. bionic 版 ----------
echo "[5] 编译 bionic 版（NDK）"
if [ -n "${NDK_ROOT:-}" ] && [ -d "${NDK_ROOT:-}" ]; then
    TC="$NDK_ROOT/toolchains/llvm/prebuilt"
    case "$(uname -s)" in
        Linux*)  TC="$TC/linux-x86_64" ;;
        Darwin*) TC="$TC/darwin-x86_64" ;;
        *)       TC="$TC/windows-x86_64" ;;
    esac
    CC_B="$TC/bin/aarch64-linux-android29-clang"
    if [ -x "$CC_B" ]; then
        FAIL=0
        for f in $SOURCES; do
            printf "    %-12s " "$f.c"
            if $CC_B -c -O2 -fPIC -Wall -I"$SRC" -I"$VK_H" -I"$SPV_H" \
                 "$SRC/$f.c" -o "/tmp/xb_$f.o" 2>"/tmp/xb_$f.err"; then
                echo OK
            else
                echo FAIL; FAIL=1; head -4 "/tmp/xb_$f.err" | sed 's/^/        /'
            fi
        done
        if [ $FAIL -eq 0 ]; then
            $CC_B -shared -o "$OUT/libVkLayer_xaga_mali_compat.so" /tmp/xb_*.o \
                -Wl,-soname,libVkLayer_xaga_mali_compat.so
            echo "    ✅ $OUT/libVkLayer_xaga_mali_compat.so"
        fi
    fi
else
    echo "    ⚠️  没有 NDK_ROOT，跳过 bionic 版"
fi

# ---------- 6. 校验 ----------
echo
echo "============================================================"
echo " 产物"
echo "============================================================"
ls -la "$OUT"/*.so 2>/dev/null || echo "  （无）"
echo
echo "guest 侧部署:"
echo "  cp libVkLayer_xaga_mali_compat_glibc.so <guest>/usr/local/lib/libVkLayer_xaga_mali_compat.so"
echo "  cp VkLayer_xaga_mali_compat.json <guest>/usr/local/share/vulkan/implicit_layer.d/"
echo
echo "验证层是否被加载（必须用 VK_LOADER_DEBUG）:"
echo "  VK_LOADER_DEBUG=layer,error ./your_app"
