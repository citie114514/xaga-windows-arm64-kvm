#!/usr/bin/env python3
"""
0020 · 强制启用 dma_buf 导出，并打印厂商驱动报的真实 external-memory 属性

背景:
    0018 的 `VKR_NO_AHB=1` 报 "mem is not exportable"，根因是
    `is_dma_buf_fd_export_supported` 为假：

        vkr_physical_device.c
        vk->GetPhysicalDeviceExternalBufferProperties(handle, &info, &props);
        is_dma_buf_fd_export_supported =
            (features & VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT) &&
            (exportFromImportedHandleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT);

    这个判断用 `VK_BUFFER_USAGE_TRANSFER_SRC_BIT` 去问，Mali 很可能
    只在特定 usage 下报可导出，或者 `exportFromImportedHandleTypes`
    里不带 DMA_BUF —— 于是 flag 为假，venus 就不给内存加导出属性，
    后面 `vkGetMemoryFdKHR` 无从谈起，只能退回 AHB。

    但 AHB 的 fd 不支持 lseek、也 mmap 不了（见
    FINDING-venus-mapmemory.md），所以必须让 venus 走真 dma_buf。

做法:
    1. 打印 props 的真实位，下次不用再猜
    2. `VKR_FORCE_DMA_BUF_EXPORT=1` 时，只要驱动声明了
       VK_EXT_external_memory_dma_buf，就强制把 flag 置真

用法:
    VKR_NO_AHB=1 VKR_FORCE_DMA_BUF_EXPORT=1 ./virgl_render_server ...
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_physical_device.c")
MARK = "VKR_FORCE_DMA_BUF_EXPORT"

OLD = """      physical_dev->is_dma_buf_fd_export_supported =
         (props.externalMemoryProperties.externalMemoryFeatures &
          VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT) &&
         (props.externalMemoryProperties.exportFromImportedHandleTypes &
          VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT);
   }"""

NEW = """      physical_dev->is_dma_buf_fd_export_supported =
         (props.externalMemoryProperties.externalMemoryFeatures &
          VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT) &&
         (props.externalMemoryProperties.exportFromImportedHandleTypes &
          VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT);
      /* ===== VKR_FORCE_DMA_BUF_EXPORT begin ===== */
      vkr_log("ext mem dma_buf: features=0x%x exportFromImported=0x%x "
              "compatible=0x%x exportable=%d",
              props.externalMemoryProperties.externalMemoryFeatures,
              props.externalMemoryProperties.exportFromImportedHandleTypes,
              props.externalMemoryProperties.compatibleHandleTypes,
              (int)physical_dev->is_dma_buf_fd_export_supported);
      {
         const char *f = getenv("VKR_FORCE_DMA_BUF_EXPORT");
         if (f && *f && strcmp(f, "0") != 0 &&
             !physical_dev->is_dma_buf_fd_export_supported) {
            physical_dev->is_dma_buf_fd_export_supported = true;
            vkr_log("forced is_dma_buf_fd_export_supported = true");
         }
      }
      /* ===== VKR_FORCE_DMA_BUF_EXPORT end ===== */
   }"""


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
