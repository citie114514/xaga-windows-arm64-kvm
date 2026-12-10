#!/usr/bin/env python3
"""
0039 · 打印 venus 资源的创建与导入，定位 invalid res_id 9

现象（见 FINDING-VENUS-PANVK-WORKS.md）：
    venus + PanVK 枚举通过后，vkmark 跑到一半宿主报
        vkr: failed to import resource: invalid res_id 9
        vkr: vkAllocateMemory resulted in CS error
    res 7/8 都成功建了 blob，到 res 9 时宿主说没有这个 id。

做法：
    在 vkr_context_create_resource / vkr_context_import_resource 里
    打印 res_id 与结果，看 res 9 到底是「没建」还是「建了又没了」。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_context.c")
MARK = "VKR_LOG_RESOURCES"

OLD = """   /* blob_id == 0 does not refer to an existing VkDeviceMemory, but implies a shm
    * allocation. It is logically contiguous and it can be exported.
    */
   if (!blob_id && blob_flags == VIRGL_RENDERER_BLOB_FLAG_USE_MAPPABLE)
      return vkr_context_create_resource_from_shm(ctx, res_id, blob_size, out_blob);

   return vkr_context_create_resource_from_device_memory(ctx, res_id, blob_id, blob_size,
                                                         blob_flags, out_blob);"""

NEW = """   /* ===== VKR_LOG_RESOURCES begin ===== */
   {
      bool r;
      if (!blob_id && blob_flags == VIRGL_RENDERER_BLOB_FLAG_USE_MAPPABLE)
         r = vkr_context_create_resource_from_shm(ctx, res_id, blob_size, out_blob);
      else
         r = vkr_context_create_resource_from_device_memory(ctx, res_id, blob_id, blob_size,
                                                            blob_flags, out_blob);
      vkr_log("create_resource res=%u blob_id=%" PRIu64 " size=%" PRIu64
              " flags=0x%x -> ok=%d type=%d fd=%d",
              res_id, blob_id, blob_size, blob_flags, (int)r,
              r ? (int)out_blob->type : -1, r ? out_blob->u.fd : -1);
      return r;
   }
   /* ===== VKR_LOG_RESOURCES end ===== */"""

IMPORT_OLD = """bool
vkr_context_import_resource(struct vkr_context *ctx,
                            uint32_t res_id,"""

IMPORT_NEW = """bool
vkr_context_import_resource(struct vkr_context *ctx,
                            uint32_t res_id,"""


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
