#!/usr/bin/env python3
"""
0036 · AHB 改用 AHARDWAREBUFFER_FORMAT_BLOB 分配线性字节缓冲

前面几次尝试的失败记录：
    原版（RGBA8888 + COLOR_OUTPUT）      -> vkAllocateMemory -2（导入被拒）
    0034（再叠 DATA_BUFFER）              -> AHB allocate failed: 1
    0035（DATA_BUFFER 替换 COLOR_OUTPUT） -> AHB allocate failed: 1

原因：`GPU_DATA_BUFFER` 这个 usage 要求 **format 是 BLOB**
（`AHARDWAREBUFFER_FORMAT_BLOB` = 0x21），它表示「一块线性字节缓冲」，
不是图像。配 RGBA8888 用 DATA_BUFFER，gralloc 会直接拒绝分配。

正确写法（Android 官方对线性数据缓冲的推荐）：
    format = AHARDWAREBUFFER_FORMAT_BLOB
    width  = size   (字节数，BLOB 格式下 width 直接就是字节数)
    height = 1
    usage  = CPU_READ_OFTEN | CPU_WRITE_OFTEN | GPU_DATA_BUFFER

顺带把 0033 的 size/4 折算改回来（BLOB 下不需要按像素折算）。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_BLOB_FORMAT"

OLD_WIDTH = """      .width  = (uint32_t)((size + 3) / 4),   /* 每像素 4 字节，height=1 */"""
NEW_WIDTH = """      .width  = (uint32_t)size,   /* BLOB 格式下 width 就是字节数 */"""

OLD_FMT = """      .format = vkr_ahb_format_from_vk(VK_FORMAT_UNDEFINED),"""
NEW_FMT = """      .format = AHARDWAREBUFFER_FORMAT_BLOB,   /* 线性字节缓冲 */"""

OLD_FMT2 = """      .format = AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM,"""
NEW_FMT2 = """      .format = AHARDWAREBUFFER_FORMAT_BLOB,"""


def patch(old, new, label):
    with open(TARGET, encoding="utf-8") as f:
        s = f.read()
    if new in s:
        print("%s: already applied" % label)
        return True
    if old not in s:
        print("%s: SKIP (anchor not found)" % label)
        return None
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(s.replace(old, new, 1))
    print("%s: applied" % label)
    return True


# 1) width 改回字节数
patch(OLD_WIDTH, NEW_WIDTH, "width")
# 2) format 改 BLOB（两种可能的写法都试）
r1 = patch(OLD_FMT, NEW_FMT, "format-call")
if r1 is None:
    patch(OLD_FMT2, NEW_FMT2, "format-const")
print("done")
