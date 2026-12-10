#!/usr/bin/env python3
"""
0029 · 修 0026：AHB 的**导入**句柄类型必须保持 DMA_BUF，不能强制 OPAQUE

实测（0028 的日志）：
    vkAllocateMemory FAILED id=6 ret=-1000072003 size=4096 type=0 vft=0x3
    vkAllocateMemory FAILED id=8 ret=-1000072003 size=4096 type=0 vft=0x3

`-1000072003` = **VK_ERROR_INVALID_EXTERNAL_HANDLE**。

原因：0026 为了走 OPAQUE 导出，把 `vkr_ahb_alloc()` 里给
VkImportMemoryFdInfoKHR 的 handle_type 也强制成了 OPAQUE_FD，
但 AHardwareBuffer 的 fd 实际是 **dma_buf**，Mali 不接受按 OPAQUE_FD
导入 → INVALID_EXTERNAL_HANDLE → 对象建不出来 → 后面
`vkBindBufferMemory2` 找不到 id=8 的 device memory → CS error。

正确做法：
    导入仍按 DMA_BUF（AHB 的 fd 本来就是 dma_buf），
    只把「导出」那一步选成 OPAQUE（由 VKR_PREFER_OPAQUE + valid_fd_types 控制）。

做法：把 handle_type 的强制改成受独立开关
`VKR_AHB_FORCE_OPAQUE_IMPORT` 控制，默认关。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_FORCE_OPAQUE_IMPORT"

OLD = """   {
      const char *o = getenv("VKR_AHB_OPAQUE");
      if (o && *o && strcmp(o, "0") != 0)
         handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;
   }"""

NEW = """   {
      /* AHB 的 fd 是 dma_buf，导入必须按 DMA_BUF；按 OPAQUE_FD 导入会得到
       * VK_ERROR_INVALID_EXTERNAL_HANDLE(-1000072003)。
       * 只有显式要试才开这个开关。 */
      const char *o = getenv("VKR_AHB_FORCE_OPAQUE_IMPORT");
      if (o && *o && strcmp(o, "0") != 0)
         handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;
   }"""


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
