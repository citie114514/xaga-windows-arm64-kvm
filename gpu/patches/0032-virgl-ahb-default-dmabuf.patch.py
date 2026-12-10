#!/usr/bin/env python3
"""
0032 · AHB 分配器在没有 export_info 时也按 DMA_BUF 分配

问题（见 FINDING-venus-proxy-fd.md）：
    两个分支是互斥的，而且互相拆台：

      if (is_dma_buf_fd_export_supported || ...) {
         加 local_export_info，valid_fd_types |= DMABUF     <- 走这条就没了 AHB
      } else if (EXT_external_memory_dma_buf) {
         vkr_ahb_alloc(...)                                 <- 走这条才有 AHB
      }

    而 `vkr_ahb_alloc()` 第一件事就是：

         if (!handle_type) return VK_SUCCESS;   /* 没有外部句柄要求时 */

    于是「不强制 dma_buf 导出」时 export_info 为空 → handle_type=0 →
    AHB 直接提前返回、什么都不分配 → mem->gbm_bo 为 NULL →
    OPAQUE 导出拿不到 fd → blob 建不起来 → vkMapMemory 失败。

做法：
    去掉这个提前返回：没有 handle_type 时默认按 DMA_BUF 分配 AHB
    （我们已经在 `EXT_external_memory_dma_buf` 分支里了，本来就是 dma_buf 场景）。
    这样 mem->gbm_bo 一定被设置，配合 0026/0027/0031 就能走 OPAQUE 导出。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_DEFAULT_DMABUF"

OLD = """   /* 没有外部句柄要求时，走普通 Vulkan 分配（venus 内部用） */
   if (!handle_type)
      return VK_SUCCESS;"""

NEW = """   /* ===== VKR_AHB_DEFAULT_DMABUF begin =====
    * 原来这里直接 return VK_SUCCESS（不分配），导致 mem->gbm_bo 为 NULL，
    * 后面 OPAQUE 导出就拿不到 fd。我们已经在 dma_buf 回退分支里了，
    * 没有显式句柄要求时按 DMA_BUF 分配即可。
    */
   if (!handle_type)
      handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
   /* ===== VKR_AHB_DEFAULT_DMABUF end ===== */"""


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
