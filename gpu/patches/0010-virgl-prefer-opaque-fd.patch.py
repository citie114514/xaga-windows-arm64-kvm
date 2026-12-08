#!/usr/bin/env python3
"""
0010 · Android 上 venus 优先用 OPAQUE(AHB) 而不是 dma_buf

现象:
    vulkaninfo 能枚举出 Mali-G610，但一跑真实负载（vkmark）就崩：

        virgl_render_server: vkr: mem dma_buf_size 0 < blob_size 4096
        FORTIFY: pthread_mutex_lock called on a destroyed mutex
        backtrace: HandleUsingDestroyedMutex -> pthread_mutex_lock
                   -> virgl_render_server (abort)

    render server 变成僵尸进程。

根因:
    src/venus/vkr_device_memory.c 里选择导出类型时**优先 dmabuf**：

        } else if (can_export_dma_buf) {
           /* prefer dmabuf for easier mapping? */
           fd_type = VIRGL_RESOURCE_FD_DMABUF;
           ...
        } else if (can_export_opaque) {
           /* prefer opaque for performance? */
           fd_type = VIRGL_RESOURCE_FD_OPAQUE;

    Android 没有 /dev/udmabuf，PanVK 虽然报告支持 dma_buf 扩展，
    但导出的 fd 实际大小是 0（lseek 返回 0），于是：
        dma_buf_size 0 < blob_size 4096  →  return false
    上层拿不到 blob → 后续释放路径撞上已销毁的 mutex → abort。

解法:
    加环境变量 VKR_PREFER_OPAQUE=1，把 OPAQUE(AHB) 分支提到 dmabuf 之前。
    Android 上 AHB 是唯一的真实硬件缓冲路径（0001 补丁已实现 AHB 分配器）。

用法:
    python3 0010-virgl-prefer-opaque-fd.patch.py <virglrenderer 源码根>
    运行: VKR_PREFER_OPAQUE=1 ./virgl_render_server ...
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_PREFER_OPAQUE"

OLD = """   } else if (can_export_dma_buf) {
      /* prefer dmabuf for easier mapping? */
      fd_type = VIRGL_RESOURCE_FD_DMABUF;
      handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
   } else if (can_export_opaque) {
      /* prefer opaque for performance? */
      fd_type = VIRGL_RESOURCE_FD_OPAQUE;"""

NEW = """   } else if (can_export_opaque && (!can_export_dma_buf || getenv("VKR_PREFER_OPAQUE"))) {
      /* ===== VKR_PREFER_OPAQUE begin =====
       * Android 没有 /dev/udmabuf。PanVK 虽报告支持 dma_buf 扩展，但导出的
       * fd 实际大小是 0（lseek 返回 0），后续 dma_buf_size < blob_size 检查
       * 直接失败，上层释放路径还会撞上已销毁的 mutex 导致 abort。
       * 这里让 OPAQUE(AHB) 优先（AHB 分配器见 0001 补丁）。
       */
      fd_type = VIRGL_RESOURCE_FD_OPAQUE;
      handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;

      STATIC_ASSERT(sizeof(vulkan_info.device_uuid) == VK_UUID_SIZE);
      STATIC_ASSERT(sizeof(vulkan_info.driver_uuid) == VK_UUID_SIZE);

      const VkPhysicalDeviceIDProperties *id_props =
         &mem->device->physical_device->id_properties;
      memcpy(vulkan_info.device_uuid, id_props->deviceUUID, VK_UUID_SIZE);
      memcpy(vulkan_info.driver_uuid, id_props->driverUUID, VK_UUID_SIZE);

      vulkan_info.allocation_size = mem->allocation_size;
      vulkan_info.memory_type_index = mem->memory_type_index;
      /* ===== VKR_PREFER_OPAQUE end ===== */
   } else if (can_export_dma_buf) {
      /* prefer dmabuf for easier mapping? */
      fd_type = VIRGL_RESOURCE_FD_DMABUF;
      handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
   } else if (can_export_opaque) {
      /* prefer opaque for performance? */
      fd_type = VIRGL_RESOURCE_FD_OPAQUE;"""

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0
    if OLD not in src:
        print("ERROR: anchor not found")
        return 1
    src = src.replace(OLD, NEW, 1)
    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
