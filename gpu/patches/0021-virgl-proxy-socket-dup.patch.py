#!/usr/bin/env python3
"""
0021 · proxy 的 per-context socket 改用 dup 出来的副本

背景（见 FINDING-venus-proxy-fd.md）：
    venus 的 blob 创建走 proxy socket，运行中报
        failed to send message: Bad file descriptor
    而该 fd 在 context 创建时通过了 proxy_socket_is_seqpacket() 校验，
    说明它是之后被某处 close() 误关的 —— 典型的 fd 号被复用/双关。

做法：
    proxy_socket_init() 里把传入的 fd 再 dup 一份（F_DUPFD_CLOEXEC, >=64）
    作为实际使用的 fd。如果原 fd 号被别处误关，副本仍然有效，
    proxy 通信不再中断。

    VKR_PROXY_SOCKET_DUP=1 打开（默认关，保持上游行为）。

注意：这是 workaround，不是根治。它把「谁误关了 fd」这个问题绕过去，
      但如果那个 close 关的是别的资源，仍可能有副作用。
      真正的根治要用 strace -e trace=close,dup 定位误关点。

用法:
    VKR_PROXY_SOCKET_DUP=1 ./virgl_render_server ...
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/proxy/proxy_socket.c")
MARK = "VKR_PROXY_SOCKET_DUP"

INC_OLD = "#include <poll.h>"
INC_NEW = """#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>"""

OLD = """void
proxy_socket_init(struct proxy_socket *socket, int fd)
{
   /* TODO make fd non-blocking and perform io with timeout */
   assert(fd >= 0);
   *socket = (struct proxy_socket){
      .fd = fd,
   };
}"""

NEW = """void
proxy_socket_init(struct proxy_socket *socket, int fd)
{
   /* TODO make fd non-blocking and perform io with timeout */
   assert(fd >= 0);
   /* ===== VKR_PROXY_SOCKET_DUP begin =====
    * 运行中这个 fd 会被别处 close() 误关，导致 blob 创建报 EBADF。
    * 用 dup 到高位（>=64）的副本规避 fd 号复用。
    */
   {
      const char *d = getenv("VKR_PROXY_SOCKET_DUP");
      if (d && *d && strcmp(d, "0") != 0) {
         const int nfd = fcntl(fd, F_DUPFD_CLOEXEC, 64);
         if (nfd >= 0) {
            proxy_log("proxy socket fd %d -> dup %d", fd, nfd);
            fd = nfd;
         } else {
            proxy_log("proxy socket dup failed: %s", strerror(errno));
         }
      }
   }
   /* ===== VKR_PROXY_SOCKET_DUP end ===== */
   *socket = (struct proxy_socket){
      .fd = fd,
   };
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
    if INC_OLD not in src:
        print("FAIL: include anchor not found")
        return 1
    src = src.replace(INC_OLD, INC_NEW, 1)
    src = src.replace(OLD, NEW, 1)
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
