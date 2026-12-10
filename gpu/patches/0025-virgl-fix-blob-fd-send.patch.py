#!/usr/bin/env python3
"""
0025 · 修 blob fd 的发送：低 fd 号 dup 到高位，无效就不带 fd 发

根因（见 FINDING-venus-proxy-fd.md）：
    render server 的 stdin 是关的，`vkGetMemoryFdKHR()` 分配新 fd 时会
    拿到 **0**。而 render_context_dispatch_create_resource() 无条件把它
    塞进 SCM_RIGHTS：

        render_socket_send_reply_with_fds(..., &res_fd, 1);

    传 fd 0 本身合法（等于把 stdin 传出去），但 fd 0 在 sendmsg 之前
    可能又被关闭，于是 sendmsg 返回 EBADF，**整条 reply 丢失**
    → 宿主回 VIRTGPU_RESP_ERR_UNSPEC
    → guest 的 RESOURCE_CREATE_BLOB 失败
    → 资源没有宿主后端 → vkMapMemory 返回 -5 → fence 全挂。

做法：
    1. res_fd 落在 0/1/2 时，先 dup 到 >=64 的高位再发（避免把 stdio 传出去）
    2. res_fd 无效（fcntl 失败）时，改为发不带 fd 的 reply，并打日志
    3. 顺手把 vkr_context_create_resource_from_device_memory 里栈上的
       `struct virgl_context_blob blob;` 初始化为 {0}
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
CTX = os.path.join(SRC, "server/render_context.c")
MEM = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_FIX_BLOB_FD_SEND"

CTX_OLD = """   /* ===== VKR_LOG_BLOB_FD begin ===== */
   render_log("blob res=%u fd_type=%d res_fd=%d fcntl=%d", req->res_id,
              (int)reply.fd_type, res_fd, fcntl(res_fd, F_GETFD));
   /* ===== VKR_LOG_BLOB_FD end ===== */
   ok =
      render_socket_send_reply_with_fds(&ctx->socket, &reply, sizeof(reply), &res_fd, 1);
   close(res_fd);

   return ok;"""

CTX_NEW = """   /* ===== VKR_FIX_BLOB_FD_SEND begin =====
    * render server 的 stdin 是关的，vkGetMemoryFdKHR 会返回 fd 0。
    * 直接把 0 塞进 SCM_RIGHTS 有两个问题：把 stdio 传出去、以及 fd 0
    * 在 sendmsg 前被关掉时报 EBADF 导致整条 reply 丢失。
    */
   render_log("blob res=%u fd_type=%d res_fd=%d fcntl=%d", req->res_id,
              (int)reply.fd_type, res_fd, fcntl(res_fd, F_GETFD));

   if (res_fd >= 0 && res_fd <= 2) {
      const int nfd = fcntl(res_fd, F_DUPFD_CLOEXEC, 64);
      if (nfd >= 0) {
         close(res_fd);
         res_fd = nfd;
         render_log("blob res=%u low fd -> dup %d", req->res_id, nfd);
      }
   }

   if (res_fd < 0 || fcntl(res_fd, F_GETFD) < 0) {
      render_log("blob res=%u has no valid fd (%d), reply without fd", req->res_id,
                 res_fd);
      if (res_fd >= 0)
         close(res_fd);
      return render_socket_send_reply(&ctx->socket, &reply, sizeof(reply));
   }

   ok =
      render_socket_send_reply_with_fds(&ctx->socket, &reply, sizeof(reply), &res_fd, 1);
   close(res_fd);

   return ok;
   /* ===== VKR_FIX_BLOB_FD_SEND end ===== */"""

MEM_OLD = """   struct virgl_context_blob blob;
   if (!vkr_device_memory_export_blob(mem, blob_size, blob_flags, &blob))"""

MEM_NEW = """   struct virgl_context_blob blob = {0}; /* VKR_FIX_BLOB_FD_SEND */
   if (!vkr_device_memory_export_blob(mem, blob_size, blob_flags, &blob))"""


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


ok = patch(CTX, CTX_OLD, CTX_NEW, "render_context.c")
ok = patch(MEM, MEM_OLD, MEM_NEW, "vkr_device_memory.c") and ok
sys.exit(0 if ok else 1)
