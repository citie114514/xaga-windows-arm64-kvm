#!/usr/bin/env python3
"""
0037 · 给 AHB 导入补上 VkMemoryDedicatedAllocateInfo

关键线索：Mali 报的 external memory 属性是
    features = 0x4        -> VK_EXTERNAL_MEMORY_FEATURE_DEDICATED_ONLY_BIT
    compatible = 0x200    -> DMA_BUF

`DEDICATED_ONLY` 的含义是：**这个 handle 只能用于专用分配**，
也就是 vkAllocateMemory 的 pNext 里必须带
`VkMemoryDedicatedAllocateInfo`（image/buffer 可以为 NULL）。

venus 走 AHB 导入时没有设这个结构，Mali 就按规范拒绝 ——
表现为 `vkAllocateMemory` 返回 VK_ERROR_OUT_OF_DEVICE_MEMORY(-2)。

做法：在 vkr_ahb_alloc() 里，把 VkMemoryDedicatedAllocateInfo 挂到
alloc_info 的 pNext 链最前面（image/buffer 都是 NULL 表示"这块内存不
绑定到特定资源"，正好符合 blob 的语义）。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_DEDICATED_ALLOC"

OLD = """   *out_ahb = ahb;
   *out_fd_info = (VkImportMemoryFdInfoKHR){
      .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
      .pNext = NULL,
      .fd = fd,
      .handleType = handle_type,
   };"""

NEW = """   *out_ahb = ahb;
   /* ===== VKR_DEDICATED_ALLOC begin =====
    * Mali 的 dma_buf 带 DEDICATED_ONLY 特性（features=0x4），
    * 导入时必须提供 VkMemoryDedicatedAllocateInfo，否则返回
    * VK_ERROR_OUT_OF_DEVICE_MEMORY。image/buffer 为 NULL 表示
    * 「不绑定到特定资源」，正是 blob 的语义。
    */
   {
      static VkMemoryDedicatedAllocateInfo dedicated_info;
      dedicated_info = (VkMemoryDedicatedAllocateInfo){
         .sType = VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO,
         .pNext = NULL,
         .image = VK_NULL_HANDLE,
         .buffer = VK_NULL_HANDLE,
      };
      *out_fd_info = (VkImportMemoryFdInfoKHR){
         .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
         .pNext = &dedicated_info,
         .fd = fd,
         .handleType = handle_type,
      };
   }
   /* ===== VKR_DEDICATED_ALLOC end ===== */"""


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
