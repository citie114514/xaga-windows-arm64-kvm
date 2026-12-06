#!/usr/bin/env python3
"""
0001 · venus AHB 分配器

问题:
    virglrenderer 的 venus renderer 只通过 minigbm 分配可导出的设备内存，
    而 minigbm 需要 /dev/dri render node。Android app 沙箱没有这个节点。

    Android 上因此报:
        vkr: minigbm_allocation is not enabled
        vkBindBufferMemory2 CS error
        VTEST_CLIENT_ERROR_CONTEXT_FAILED

解法:
    用 AHardwareBuffer 分配 → getNativeHandle 拿 dma-buf fd → dup →
    VkImportMemoryFdInfoKHR{DMA_BUF_BIT_EXT} 导回 Vulkan。

出处:
    Haven (glasshaven) 在 Pixel 9 Pro / Mali-G715 上验证的思路。
    本实现按 virglrenderer 1.3.0 的源码结构重写。

用法:
    python3 0001-venus-ahb-allocator.patch.py <virglrenderer 源码根>
"""
import io, os, sys, re

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")

MARK = "VKR_AHB_ALLOCATION"

AHB_BLOCK = r'''
/* ===== VKR_AHB_ALLOCATION begin =====
 * Android 没有 /dev/dri render node，minigbm 不可用。
 * 改用 AHardwareBuffer 分配，拿 dma-buf fd 后 import 回 Vulkan。
 * 只在未启用 ENABLE_GBM_ALLOCATION 且目标为 Android 时生效。
 */
#if defined(__ANDROID__) && !defined(ENABLE_GBM_ALLOCATION)

#include <android/hardware_buffer.h>
#include <unistd.h>

/* NDK 不声明这两个，但 libandroid.so 导出它们。
 * native_handle 的定义抄自 system/core/libcutils/include/cutils/native_handle.h */
typedef struct native_handle {
   int version;
   int numFds;
   int numInts;
   int data[16];
} native_handle_t;

const native_handle_t *AHardwareBuffer_getNativeHandle(const AHardwareBuffer *buffer);

/* 把 VkFormat 映射到 AHardwareBuffer_Format。venus 的分配只关心"能不能导出
 * dma-buf"，不关心具体格式（guest 侧会用自己声明的格式来解释内存），
 * 所以统一用 RGBA8888 即可。 */
static inline int
vkr_ahb_format_from_vk(UNUSED VkFormat vkfmt)
{
   return AHARDWAREBUFFER_FORMAT_R8G8B8A8_UNORM;
}

static inline int
vkr_ahb_alloc(struct vkr_physical_device *physical_dev,
              const VkMemoryAllocateInfo *alloc_info,
              void **out_ahb,
              VkImportMemoryFdInfoKHR *out_fd_info)
{
   /* 找 pNext 里有没有 dma-buf 导出/导入要求 */
   VkExternalMemoryHandleTypeFlagBits handle_type = 0;
   for (const VkBaseInStructure *s = alloc_info->pNext; s; s = s->pNext) {
      if (s->sType == VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO) {
         const VkExportMemoryAllocateInfo *e = (const void *)s;
         if (e->handleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT)
            handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT;
         else if (e->handleTypes & VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT)
            handle_type = VK_EXTERNAL_MEMORY_HANDLE_TYPE_OPAQUE_FD_BIT;
      }
   }

   /* 没有外部句柄要求时，走普通 Vulkan 分配（venus 内部用） */
   if (!handle_type)
      return VK_SUCCESS;

   VkDeviceSize size = alloc_info->allocationSize;
   if (size == 0)
      return VK_ERROR_OUT_OF_DEVICE_MEMORY;

   /* dma-buf 需要页对齐 */
   const VkDeviceSize page = 4096;
   size = (size + page - 1) & ~(page - 1);

   AHardwareBuffer_Desc desc = {
      .width  = (uint32_t)size,   /* 用 width 承载字节数，height=1 */
      .height = 1,
      .layers = 1,
      .format = vkr_ahb_format_from_vk(VK_FORMAT_UNDEFINED),
      .usage  = AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN |
                AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
                AHARDWAREBUFFER_USAGE_GPU_COLOR_OUTPUT,
      .stride = 0,
   };

   AHardwareBuffer *ahb = NULL;
   int ret = AHardwareBuffer_allocate(&desc, &ahb);
   if (ret != 0 || !ahb) {
      vkr_log("AHB allocate failed: %d (size=%" PRIu64 ")", ret, (uint64_t)size);
      return VK_ERROR_OUT_OF_DEVICE_MEMORY;
   }

   /* NDK 头文件没声明 AHardwareBuffer_getNativeHandle，但 libandroid.so 里有这个符号。
    * 手动声明后直接用，比 socketpair 传句柄干净。 */
   const native_handle_t *nh = AHardwareBuffer_getNativeHandle(ahb);
   if (!nh || nh->numFds < 1) {
      vkr_log("AHB has no fd");
      AHardwareBuffer_release(ahb);
      return VK_ERROR_OUT_OF_DEVICE_MEMORY;
   }

   int fd = os_dupfd_cloexec(nh->data[0]);
   if (fd < 0) {
      vkr_log("AHB fd dup failed");
      AHardwareBuffer_release(ahb);
      return VK_ERROR_OUT_OF_DEVICE_MEMORY;
   }

   *out_ahb = ahb;
   *out_fd_info = (VkImportMemoryFdInfoKHR){
      .sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_FD_INFO_KHR,
      .pNext = NULL,
      .fd = fd,
      .handleType = handle_type,
   };

   vkr_log("AHB allocated %" PRIu64 " bytes, fd=%d, type=%d", (uint64_t)size, fd, handle_type);
   return VK_SUCCESS;
}

static inline void
vkr_ahb_free(void *ahb)
{
   if (ahb)
      AHardwareBuffer_release((AHardwareBuffer *)ahb);
}

#endif /* __ANDROID__ && !ENABLE_GBM_ALLOCATION */
/* ===== VKR_AHB_ALLOCATION end ===== */
'''

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0

    # 1) 在 GBM fallback 的 #endif 之后插入 AHB 实现
    anchor = "#endif /* ENABLE_GBM_ALLOCATION */"
    if anchor not in src:
        print("ERROR: 找不到 ENABLE_GBM_ALLOCATION 的 #endif")
        return 1
    src = src.replace(anchor, anchor + "\n" + AHB_BLOCK, 1)

    # 2) 在 vkAllocateMemory 里，把 gbm 调用点改成先试 AHB
    old_call = """         args->ret = vkr_gbm_get_fd_info_from_allocation_info("""
    if old_call not in src:
        print("ERROR: 找不到 gbm 调用点")
        return 1

    new_call = """#if defined(__ANDROID__) && !defined(ENABLE_GBM_ALLOCATION)
         args->ret = vkr_ahb_alloc(physical_dev, alloc_info, &gbm_bo, &local_import_info);
         if (args->ret == VK_SUCCESS && gbm_bo)
            alloc_info->pNext = &local_import_info;
#else
         args->ret = vkr_gbm_get_fd_info_from_allocation_info("""

    src = src.replace(old_call, new_call, 1)

    # 补上 #else 分支的结尾
    # 找到该调用后面紧跟的 ");" 与后续行，在合适位置加 #endif
    # 简化：直接在 gbm 调用语句结束后加 #endif
    idx = src.find(new_call)
    if idx < 0:
        print("ERROR: 替换失败")
        return 1
    tail = src[idx:]
    # 找到 gbm 调用结束的 ");"
    m = re.search(r'vkr_gbm_get_fd_info_from_allocation_info\([^;]*?\);', tail, re.S)
    if not m:
        print("ERROR: 找不到 gbm 调用结尾")
        return 1
    end = idx + m.end()
    src = src[:end] + "\n#endif" + src[end:]

    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
