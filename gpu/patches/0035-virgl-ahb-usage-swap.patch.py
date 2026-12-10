#!/usr/bin/env python3
"""
0035 · AHB 的 usage 改成「DATA_BUFFER 替换 COLOR_OUTPUT」而不是两者并存

0034 把 GPU_DATA_BUFFER 和 GPU_COLOR_OUTPUT 同时打开后，
`AHardwareBuffer_allocate()` 直接失败：

    vkr: AHB allocate failed: 1 (size=4096)

说明这个 gralloc 实现不接受「RGBA8888 + 渲染目标 + 数据缓冲」的组合。

venus 的 blob 是纯线性内存（buffer / 存储），根本不是渲染目标，
所以正确做法是**只保留 DATA_BUFFER**，把 COLOR_OUTPUT 去掉。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_USAGE_SWAP"

OLD = """      .usage  = AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN |
                AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
                AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT |
                AHARDWAREBUFFER_USAGE_GPU_DATA_BUFFER,"""

NEW = """      /* ===== VKR_AHB_USAGE_SWAP begin =====
       * blob 是纯线性内存，不是渲染目标。COLOR_OUTPUT 和 DATA_BUFFER
       * 同时开会让 gralloc 拒绝分配（AHB allocate failed: 1），
       * 所以只保留 DATA_BUFFER。
       */
      .usage  = AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN |
                AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
                AHARDWAREBUFFER_USAGE_GPU_DATA_BUFFER,"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        s = f.read()
    if MARK in s:
        print("already applied")
        return 0
    if OLD not in s:
        print("FAIL: anchor not found")
        return 1
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(s.replace(OLD, NEW, 1))
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
