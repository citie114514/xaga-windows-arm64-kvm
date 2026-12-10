#!/usr/bin/env python3
"""
0034 · AHB 增加 GPU_DATA_BUFFER 用途

0033 修完尺寸后 Mali 仍然返回 -2 (VK_ERROR_OUT_OF_DEVICE_MEMORY)，
说明它不接受这个 dma_buf 的导入。

0001 的 usage 是：
    CPU_READ_OFTEN | CPU_WRITE_OFTEN | GPU_COLOR_OUTPUT

`GPU_COLOR_OUTPUT` 是给「渲染目标图像」用的。venus 的 blob 是**任意
线性内存**（buffer / 存储），gralloc 需要 `GPU_DATA_BUFFER` 才会分配
成 Mali 可导入的线性布局。

做法：加上 AHARDWAREBUFFER_USAGE_GPU_DATA_BUFFER。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_USAGE_DATA_BUFFER"

OLD = """      .usage  = AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN |
                AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
                AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT,"""

NEW = """      /* ===== VKR_AHB_USAGE_DATA_BUFFER begin =====
       * blob 是任意线性内存，不是渲染目标。加 GPU_DATA_BUFFER 让 gralloc
       * 分配成 Mali 可导入的线性布局，否则导入会返回 OUT_OF_DEVICE_MEMORY。
       */
      .usage  = AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN |
                AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
                AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT |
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
