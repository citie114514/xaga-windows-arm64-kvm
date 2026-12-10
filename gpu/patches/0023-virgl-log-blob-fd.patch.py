#!/usr/bin/env python3
"""
0023 · 打印要经 SCM_RIGHTS 传出去的 blob fd 及其有效性

背景（见 FINDING-venus-proxy-fd.md）：
    render_socket 的 socket fd 本身是有效的（fcntl(F_GETFD)=1），
    但 sendmsg 返回 EBADF —— 这在 Linux 上只有一个解释：
    **SCM_RIGHTS 里要传的那个 fd 已经失效**。

    所以真正坏的是 blob 的 fd，不是 socket。

做法：
    在 render_context_dispatch_create_resource() 里，发送前打印
    res_fd 的数值和 fcntl(F_GETFD) 结果；同时打印 fd_type。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "server/render_context.c")
MARK = "VKR_LOG_BLOB_FD"

OLD = """   ok =
      render_socket_send_reply_with_fds(&ctx->socket, &reply, sizeof(reply), &res_fd, 1);
   close(res_fd);"""

NEW = """   /* ===== VKR_LOG_BLOB_FD begin ===== */
   render_log("blob res=%u fd_type=%d res_fd=%d fcntl=%d", req->res_id,
              (int)reply.fd_type, res_fd, fcntl(res_fd, F_GETFD));
   /* ===== VKR_LOG_BLOB_FD end ===== */
   ok =
      render_socket_send_reply_with_fds(&ctx->socket, &reply, sizeof(reply), &res_fd, 1);
   close(res_fd);"""

INC_OLD = """#include "render_context.h\""""
INC_NEW = """#include "render_context.h"

#include <fcntl.h>"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()
    if MARK in src:
        print("already applied")
        return 0
    for name, old in (("call", OLD), ("include", INC_OLD)):
        if old not in src:
            print("FAIL: %s anchor not found" % name)
            return 1
    src = src.replace(INC_OLD, INC_NEW, 1)
    src = src.replace(OLD, NEW, 1)
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
