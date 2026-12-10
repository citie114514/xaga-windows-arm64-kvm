#!/bin/bash
cd /mnt/c/Users/citie/xaga-windows-arm64-kvm/gpu/releases || exit 1
CC=/home/citie/android-ndk-r27b/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android29-clang
"$CC" -O2 -o vkprobe vkprobe.c -ldl 2>&1 | head -5
ls -la vkprobe 2>/dev/null
