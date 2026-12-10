#!/usr/bin/env python3
"""
0028 · 打印每次 vkAllocateMemory 的对象 id 与结果

背景：0027 之后 OPAQUE 路径通了，但 venus 报
    vkr: failed to look up object 8 of type 8
    vkr: vkBindBufferMemory2 resulted in CS error
type 8 = VK_OBJECT_TYPE_DEVICE_MEMORY，说明 guest 引用的 device memory
对象在宿主对象表里不存在 —— 也就是前面某次 vkAllocateMemory 没真正建对象。

做法：在 vkr_dispatch_vkAllocateMemory 里，成功和失败都打印
对象 id / 大小 / valid_fd_types，和 guest 侧看到的 id 对照。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_LOG_ALLOC_MEMORY"

OLD = """   struct vkr_device_memory *mem = vkr_device_memory_create_and_add(ctx, args);
   if (!mem) {
      if (local_import_info.fd >= 0)
         close(local_import_info.fd);
      if (gbm_bo)
         vkr_gbm_bo_destroy(gbm_bo);
      return;
   }
"""

NEW = """   struct vkr_device_memory *mem = vkr_device_memory_create_and_add(ctx, args);
   /* ===== VKR_LOG_ALLOC_MEMORY begin ===== */
   {
      const vkr_object_id id =
         vkr_cs_handle_load_id((const void **)args->pMemory, VK_OBJECT_TYPE_DEVICE_MEMORY);
      if (!mem) {
         vkr_log("vkAllocateMemory FAILED id=%" PRIu64 " ret=%d size=%" PRIu64
                 " type=%u vft=0x%x",
                 id, (int)args->ret, (uint64_t)alloc_info->allocationSize,
                 mem_type_index, valid_fd_types);
      } else {
         vkr_log("vkAllocateMemory ok id=%" PRIu64 " size=%" PRIu64 " type=%u vft=0x%x",
                 id, (uint64_t)alloc_info->allocationSize, mem_type_index,
                 valid_fd_types);
      }
   }
   /* ===== VKR_LOG_ALLOC_MEMORY end ===== */
   if (!mem) {
      if (local_import_info.fd >= 0)
         close(local_import_info.fd);
      if (gbm_bo)
         vkr_gbm_bo_destroy(gbm_bo);
      return;
   }
"""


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
