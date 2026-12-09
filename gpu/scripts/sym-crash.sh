#!/bin/bash
B=/home/citie/xaga-gpu/virglrenderer/build-android-static/server/virgl_render_server
A=/home/citie/android-ndk-r27b/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-addr2line
ls -la "$B" || exit 1
for a in 0x10a124 0x1274a8 0x119f58 0x11a32c; do
    echo "--- $a"
    "$A" -f -C -e "$B" "$a"
done
