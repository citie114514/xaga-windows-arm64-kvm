#!/usr/bin/env python3
"""
0026 · 让 AHB 分配的内存可以按 OPAQUE 导出（走 hostmem 窗口映射）

问题链（见 FINDING-venus-proxy-fd.md）：
    Mali 专有驱动 **不能导出 dma_buf**（GetPhysicalDeviceExternalBufferProperties
    报 features=0x4 只有 DEDICATED_ONLY），所以 venus 在 Android 上只能靠
    补丁 0001 的 AHB 外部分配 + 导入。

    但 AHB 分支只标了 DMABUF 一种有效类型：

        valid_fd_types = 1 << VIRGL_RESOURCE_FD_DMABUF;

    于是 `vkr_device_memory_export_blob()` 只会走 DMABUF 导出，
    而 Mali 导出的那个 fd 在 guest 里 mmap 不了 → vkMapMemory 返回 -5。

    Android 上正确的做法是 **OPAQUE**：blob 通过 QEMU 的 hostmem
    PCI 窗口映射（我们有 hostmem=256M），不依赖 fd 能不能 mmap。

做法（都受环境变量控制，默认不改变行为）：
    1. `VKR_AHB_OPAQUE=1` 时，AHB 内存按 OPAQUE_FD 导入
    2. 同时把 valid_fd_types 标成 DMABUF|OPAQUE
    3. 配合已有的 0010 补丁 `VKR_PREFER_OPAQUE=1`，导出就会选 OPAQUE
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_OPAQUE"

OLD = """         alloc_info->pNext = &local_import_info;
         valid_fd_types = 1 << VIRGL_RESOURCE_FD_DMABUF;"""

NEW = """         alloc_info->pNext = &local_import_info;
         /* ===== VKR_AHB_OPAQUE begin =====
          * Mali 不能导出 dma_buf，导出的 fd 在 guest 里也 mmap 不了。
          * Android 上要走 OPAQUE + hostmem 窗口映射，所以这里必须让
          * OPAQUE 也出现在 valid_fd_types 里，否则 export 永远选不到它。
          */
         valid_fd_types = 1 << VIRGL_RESOURCE_FD_DMABUF;
         {
            const char *o = getenv("VKR_AHB_OPAQUE");
            if (o && *o && strcmp(o, "0") != 0) {
               valid_fd_types |= 1 << VIRGL_RESOURCE_FD_OPAQUE;
               vkr_log("AHB: mark OPAQUE valid (valid_fd_types=0x%x)", valid_fd_types);
            }
         }
         /* ===== VKR_AHB_OPAQUE end ===== */"""

# AHB 导入句柄类型
OLD2 = """   VkExternalMemoryHandleTypeFlagBits handle_type = 0;
   for (const VkBaseInStructure *s = alloc_info->pNext; s; s = s->pNext) {
      if (s->sType == VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO) {
         const VkExportMemoryAllocateInfo *e = (const void *)s;
         if (e->handleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT)
            handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
         else if (e->handleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT)
            handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;
      }
   }"""

NEW2 = """   VkExternalMemoryHandleTypeFlagBits handle_type = 0;
   for (const VkBaseInStructure *s = alloc_info->pNext; s; s = s->pNext) {
      if (s->sType == VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO) {
         const VkExportMemoryAllocateInfo *e = (const void *)s;
         if (e->handleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT)
            handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
         else if (e->handleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT)
            handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;
      }
   }
   /* ===== VKR_AHB_OPAQUE begin =====
    * 强制按 OPAQUE_FD 导入，配合 VKR_PREFER_OPAQUE 走 hostmem 窗口。
    */
   {
      const char *o = getenv("VKR_AHB_OPAQUE");
      if (o && *o && strcmp(o, "0") != 0)
         handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;
   }
   /* ===== VKR_AHB_OPAQUE end ===== */"""


def patch(old, new, label):
    with open(TARGET, encoding="utf-8") as f:
        s = f.read()
    if new in s:
        print("%s: already applied" % label)
        return True
    if old not in s:
        print("%s: FAIL anchor not found" % label)
        return False
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(s.replace(old, new, 1))
    print("%s: applied" % label)
    return True


ok = patch(OLD, NEW, "valid_fd_types")
ok = patch(OLD2, NEW2, "handle_type") and ok
sys.exit(0 if ok else 1)
