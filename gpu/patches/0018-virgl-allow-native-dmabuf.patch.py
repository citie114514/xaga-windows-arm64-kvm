#!/usr/bin/env python3
"""
0018 · 允许跳过 AHB 分配器，直接用厂商驱动的原生 dma_buf

背景:
    0001 的 AHB 分配器是给 PanVK 用的：PanVK 在 Android 上没法导出
    带尺寸的 dma_buf，只能走 AHardwareBuffer 拿 fd。但 AHB 的 fd
    **不支持 lseek**，`vkr_device_memory_export_blob()` 里
    `lseek(fd, 0, SEEK_END)` 返回 0 或 -1，尺寸检查直接失败：

        vkr: mem dma_buf_size 0 < blob_size 4096
        vkr: mem dma_buf_size -1 < blob_size 4096

    blob 拿不到 fd → proxy 报 "invalid reply for blob N" →
    render server 随后在 vkr_dispatch_vkCreateFence 里 SIGSEGV。

    换成系统自带的 Mali 驱动后这个妥协没必要了：Mali 原生支持
    VK_EXT_external_memory_dma_buf，vkGetMemoryFdKHR 导出的就是
    真正的 dma_buf，lseek 能拿到正确尺寸。

做法:
    `VKR_NO_AHB=1` 时跳过 "allocate dma_buf externally and force to
    import" 这一整段，让 export_info 保留下来，由厂商驱动自己
    分配可导出的内存。

用法:
    VKR_NO_AHB=1 ./virgl_render_server ...
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_NO_AHB"

OLD = "   } else if (physical_dev->EXT_external_memory_dma_buf) {"
NEW = """   } else if (physical_dev->EXT_external_memory_dma_buf &&
              !getenv("VKR_NO_AHB")) { /* ===== VKR_NO_AHB ===== */"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()
    if MARK in src:
        print("already applied")
        return 0
    if OLD not in src:
        print("FAIL: anchor not found")
        return 1
    src = src.replace(OLD, NEW, 1)
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
