#!/usr/bin/env python3
"""
0033 · 修 0001 的 AHB 尺寸 bug：width 应该是 size/4 而不是 size

实测（0028 的日志）：
    AHB allocated 4096 bytes, fd=13, type=512(DMA_BUF)
    vkAllocateMemory FAILED id=6 ret=-2       <- -2 = VK_ERROR_OUT_OF_DEVICE_MEMORY

AHB 分配成功了，但 Mali 拒绝导入。

根因在 0001 的 desc 构造：

    AHardwareBuffer_Desc desc = {
       .width  = (uint32_t)size,   /* 用 width 承载字节数，height=1 */
       .height = 1,
       .format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM,
       ...
    };

RGBA8888 是 **每像素 4 字节**，所以实际 buffer 大小是
    stride * height = (width * 4) * 1 = size * 4
即申请 4096 字节，实际拿到 16KB。Mali 按 4096 去导入一个 16KB 的
dma_buf，尺寸对不上就返回 VK_ERROR_OUT_OF_DEVICE_MEMORY。

做法：width 改成 size / 4（向上取整到 4 字节），让 buffer 字节数正好是 size。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_SIZE_FIX"

OLD = """   AHardwareBuffer_Desc desc = {
      .width  = (uint32_t)size,   /* 用 width 承载字节数，height=1 */"""

NEW = """   /* ===== VKR_AHB_SIZE_FIX begin =====
    * RGBA8888 每像素 4 字节，width=size 会让实际 buffer 变成 size*4。
    * 按 4 字节一像素折算，让总字节数正好等于 size。
    */
   AHardwareBuffer_Desc desc = {
      .width  = (uint32_t)((size + 3) / 4),   /* 每像素 4 字节，height=1 */"""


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
