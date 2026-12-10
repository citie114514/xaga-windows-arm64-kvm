#!/usr/bin/env python3
"""
0024 · 打印 blob 类型为什么是 INVALID，并把「INVALID 还带 fd 发送」改成干净失败

背景（见 FINDING-venus-proxy-fd.md）：
    render_context_dispatch_create_resource() 在 reply.fd_type 为
    VIRGL_RESOURCE_FD_INVALID(=0) 时，仍然把未初始化的 res_fd(=0)
    塞进 SCM_RIGHTS 发出去 → sendmsg 返回 EBADF → 整条 reply 丢失
    → guest 的 RESOURCE_CREATE_BLOB 拿到 UNSPEC → vkMapMemory 失败。

    而本该拦住它的 `assert(blob.type == SHM|DMABUF|OPAQUE)` 在
    release 构建里被 NDEBUG 去掉了。

做法：
    1. vkr_context_create_resource() 里打印 blob_id / 走哪条分支 / 结果 type
    2. vkr_renderer_create_resource() 把 assert 换成真正的检查，
       type 非法就 return false（而不是把垃圾传出去）
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
CTX = os.path.join(SRC, "src/venus/vkr_context.c")
REN = os.path.join(SRC, "src/venus/vkr_renderer.c")
MARK = "VKR_LOG_CREATE_RESOURCE"

CTX_OLD = """   if (!blob_id)
      return vkr_context_create_resource_from_shm(ctx, res_id, blob_size, out_blob);
   return vkr_context_create_resource_from_device_memory(ctx, res_id, blob_id, blob_size,
                                                         blob_flags, out_blob);"""

CTX_NEW = """   /* ===== VKR_LOG_CREATE_RESOURCE begin ===== */
   {
      const bool r = blob_id
         ? vkr_context_create_resource_from_device_memory(ctx, res_id, blob_id,
                                                          blob_size, blob_flags, out_blob)
         : vkr_context_create_resource_from_shm(ctx, res_id, blob_size, out_blob);
      vkr_log("create_resource res=%u blob_id=%" PRIu64 " size=%" PRIu64
              " flags=0x%x -> ok=%d type=%d fd=%d",
              res_id, blob_id, blob_size, blob_flags, (int)r,
              r ? (int)out_blob->type : -1, r ? out_blob->u.fd : -1);
      return r;
   }
   /* ===== VKR_LOG_CREATE_RESOURCE end ===== */"""

REN_OLD = """   assert(blob.type == VIRGL_RESOURCE_FD_SHM || blob.type == VIRGL_RESOURCE_FD_DMABUF ||
          blob.type == VIRGL_RESOURCE_FD_OPAQUE);

   *out_fd_type = blob.type;"""

REN_NEW = """   /* ===== VKR_LOG_CREATE_RESOURCE begin =====
    * 原来是 assert，release 构建下被 NDEBUG 去掉，于是 INVALID 的 blob
    * 带着未初始化的 fd 一路传到 sendmsg，报 EBADF。改成硬检查。
    */
   if (blob.type != VIRGL_RESOURCE_FD_SHM && blob.type != VIRGL_RESOURCE_FD_DMABUF &&
       blob.type != VIRGL_RESOURCE_FD_OPAQUE) {
      vkr_log("create_resource produced invalid blob type %d", (int)blob.type);
      return false;
   }
   /* ===== VKR_LOG_CREATE_RESOURCE end ===== */

   *out_fd_type = blob.type;"""


def patch(path, old, new, label):
    with open(path, encoding="utf-8") as f:
        s = f.read()
    if MARK in s:
        print("%s: already applied" % label)
        return True
    if old not in s:
        print("%s: FAIL anchor not found" % label)
        return False
    with open(path, "w", encoding="utf-8") as f:
        f.write(s.replace(old, new, 1))
    print("%s: applied" % label)
    return True


ok = patch(CTX, CTX_OLD, CTX_NEW, "vkr_context.c")
ok = patch(REN, REN_OLD, REN_NEW, "vkr_renderer.c") and ok
sys.exit(0 if ok else 1)
