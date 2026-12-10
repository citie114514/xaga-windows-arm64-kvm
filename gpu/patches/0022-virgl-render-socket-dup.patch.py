#!/usr/bin/env python3
"""
0022 · render server 的 per-context socket 改用 dup 副本 + 打印 fd 有效性

背景（见 FINDING-venus-proxy-fd.md 的修正部分）：
    真正报 EBADF 的是 server/render_socket.c，不是 proxy_socket.c
    （后者根本没编进 build-android-static，0021 因此无效）。

    render server 与 QEMU 之间的 per-context socket 在运行中被关掉：
        failed to send message: Bad file descriptor
    结果 blob 创建失败 → guest 内核报 RESOURCE_CREATE_BLOB UNSPEC
    → vkMapMemory 返回 -5 → fence 全挂。

做法：
    1. `VKR_RENDER_SOCKET_DUP=1` 时把 fd dup 到 >=64 的高位使用，
       规避 fd 号被复用/误关。
    2. 发送失败时把 fd 编号和 fcntl(F_GETFD) 的结果一起打出来，
       便于确认到底是「fd 被关了」还是「对端没了」。

用法:
    VKR_RENDER_SOCKET_DUP=1 ./virgl_render_server ...
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "server/render_socket.c")
MARK = "VKR_RENDER_SOCKET_DUP"

INC_OLD = """#include <errno.h>
#include <sys/socket.h>"""
INC_NEW = """#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>"""

INIT_OLD = """void
render_socket_init(struct render_socket *socket, int fd)
{
   assert(fd >= 0);
   *socket = (struct render_socket){
      .fd = fd,
   };
}"""

INIT_NEW = """void
render_socket_init(struct render_socket *socket, int fd)
{
   assert(fd >= 0);
   /* ===== VKR_RENDER_SOCKET_DUP begin =====
    * 这个 fd 在运行中会被误关（见 FINDING-venus-proxy-fd.md），
    * dup 到高位规避 fd 号复用。
    */
   {
      const char *d = getenv("VKR_RENDER_SOCKET_DUP");
      if (d && *d && strcmp(d, "0") != 0) {
         const int nfd = fcntl(fd, F_DUPFD_CLOEXEC, 64);
         if (nfd >= 0) {
            render_log("render socket fd %d -> dup %d", fd, nfd);
            fd = nfd;
         } else {
            render_log("render socket dup failed: %s", strerror(errno));
         }
      }
   }
   /* ===== VKR_RENDER_SOCKET_DUP end ===== */
   *socket = (struct render_socket){
      .fd = fd,
   };
}"""

SEND_OLD = """         render_log("failed to send message: %s", strerror(errno));"""
SEND_NEW = """         /* ===== VKR_RENDER_SOCKET_DUP begin ===== */
         render_log("failed to send message: %s (fd=%d fcntl=%d)", strerror(errno),
                    socket->fd, fcntl(socket->fd, F_GETFD));
         /* ===== VKR_RENDER_SOCKET_DUP end ===== */"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()
    if MARK in src:
        print("already applied")
        return 0
    for name, old in (("include", INC_OLD), ("init", INIT_OLD), ("send", SEND_OLD)):
        if old not in src:
            print("FAIL: %s anchor not found" % name)
            return 1
    src = src.replace(INC_OLD, INC_NEW, 1)
    src = src.replace(INIT_OLD, INIT_NEW, 1)
    src = src.replace(SEND_OLD, SEND_NEW, 1)
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
