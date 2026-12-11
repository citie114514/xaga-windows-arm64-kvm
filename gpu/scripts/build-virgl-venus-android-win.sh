#!/bin/bash
# build-virgl-venus-android-win.sh
#
# 在 Windows（MSYS bash + Android NDK）上交叉编译 venus-only 的 virglrenderer，
# 产物用于 xaga 的 venus GPU 路径。不需要 WSL。
#
# 用法：
#   bash build-virgl-venus-android-win.sh [工作目录]
#
# 环境：
#   NDK=/d/android-ndk-r27b            覆盖 NDK 路径
#   API=30                             覆盖 Android API level（必须 >= 30，见下）
#   VIRGL_TAG=virglrenderer-1.3.0      覆盖 virglrenderer 版本
#
# 产物：
#   $WORK/build/src/libvirglrenderer.so
#   $WORK/build/server/virgl_render_server
#   $WORK/build/vtest/virgl_test_server

set -euo pipefail

WORK="${1:-/c/Users/Administrator/Documents/deepseek-harness/default-workspace/virgl-build}"
NDK="${NDK:-/d/android-ndk-r27b}"
VIRGL_TAG="${VIRGL_TAG:-virglrenderer-1.3.0}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"   # gpu/ 目录

# API level 必须 >= 30：memfd_create() 是 API 30 才引入的。
# 用 29 编译时 meson 的 cc.has_function('memfd_create') 会失败，
# HAVE_MEMFD_CREATE 不被定义，venus 里整个 udmabuf 分支（含 <linux/udmabuf.h>）
# 会被 #if 掉 —— 即使宿主内核开了 CONFIG_UDMABUF，渲染器也不会用它。
API="${API:-30}"
TC="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin"
CC="$TC/aarch64-linux-android${API}-clang.cmd"
CXX="$TC/aarch64-linux-android${API}-clang++.cmd"

[ -x "$TC/llvm-ar.exe" ] || { echo "NDK 未找到: $NDK"; exit 1; }

mkdir -p "$WORK"
cd "$WORK"

# ---------- 1. 源码 ----------
if [ ! -d src/.git ]; then
  echo "== 克隆 virglrenderer $VIRGL_TAG =="
  rm -rf src
  git clone --depth 1 --branch "$VIRGL_TAG" \
      https://gitlab.freedesktop.org/virgl/virglrenderer.git src
fi

# ---------- 2. 交叉文件 ----------
cat > android-aarch64.cross <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$TC/llvm-ar.exe'
strip = '$TC/llvm-strip.exe'
ranlib = '$TC/llvm-ranlib.exe'

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'

[properties]
needs_exe_wrapper = true
EOF

# ---------- 3. 平台私有头桩 ----------
mkdir -p stubinclude/log stubinclude/cutils stubinclude/epoxy
cp "$HERE/virgl-venus-android/stubinclude/log/log.h"            stubinclude/log/log.h
cp "$HERE/virgl-venus-android/stubinclude/cutils/properties.h"  stubinclude/cutils/properties.h
cp "$HERE/virgl-venus-android/stubinclude/epoxy/gl.h"           stubinclude/epoxy/gl.h

# ---------- 4. 源码改动 ----------
# 4a. meson：epoxy / dl 改为可选（NDK 没有 epoxy；Android 的 dlopen 在 libdl）
python - "$WORK/src/meson.build" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
s = s.replace("epoxy_dep = dependency('epoxy', version: '>= 1.5.4')",
              "epoxy_dep = dependency('epoxy', version: '>= 1.5.4', required: false)")
s = s.replace("dl_dep = cc.find_library('dl', required : true)",
              "dl_dep = cc.find_library('dl', required : false)")
open(p, 'w', encoding='utf-8', newline='\n').write(s)
PY

# 4b. 没有 GL 平台时不编 vrend，改用桩
cp "$HERE/virgl-venus-android/src/vrend_stub.c" src/src/vrend_stub.c
python - "$WORK/src/src/meson.build" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
old = "virgl_sources += vrend_sources"
new = ("if have_egl or have_glx\n"
       "   virgl_sources += vrend_sources\n"
       "else\n"
       "   virgl_sources += ['vrend_stub.c']\n"
       "endif")
if old in s:
    s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8', newline='\n').write(s)
PY

# 4c. venus 设备内存：dma-heap 自行分配 + 导入
cp "$HERE/virgl-venus-android/src/venus/vkr_device_memory.c" \
   src/src/venus/vkr_device_memory.c

# ---------- 5. 配置与编译 ----------
export TMP="$WORK/tmp"; export TEMP="$TMP"; mkdir -p "$TMP"

meson setup build src \
  --cross-file android-aarch64.cross \
  -Dvenus=true -Dplatforms= -Ddrm-renderers= -Dvideo=false -Dtests=false \
  -Dvulkan-dload=true -Drender-server-worker=process \
  -Db_lundef=false \
  -Dc_args="-DHAVE_TIMESPEC_GET -DHAVE___BUILTIN_FFS -DHAVE___BUILTIN_FFSLL -I$WORK/stubinclude" \
  -Dc_link_args="-ldl -llog" \
  --prefix=/ --wipe

ninja -C build

echo
echo "== 产物 =="
ls -la build/src/libvirglrenderer.so build/server/virgl_render_server build/vtest/virgl_test_server
echo
echo "部署："
echo "  adb push build/src/libvirglrenderer.so  /data/local/tmp/venus2/"
echo "  adb push build/server/virgl_render_server /data/local/tmp/venus2/"
echo "  adb push build/vtest/virgl_test_server  /data/local/tmp/venus2/"
