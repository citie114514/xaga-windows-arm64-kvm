#!/usr/bin/env python3
"""
0030 · render server 启动时补齐 0/1/2 三个 fd

根因（见 FINDING-venus-proxy-fd.md）：
    render server 进程的 stdin 是关的（fd 0 不存在）。于是

      - `vkGetMemoryFdKHR()` / `os_dupfd_cloexec()` 分配新 fd 时
        总是落到 **0**（内核取最小空闲 fd）
      - 这些 fd 在「导出」和「发送」之间被 close，下一次又拿到 0，
        于是出现 `res_fd=0 fcntl=-1`，blob 的 fd 传不出去
      - 即使传出去了，也是把 stdio 当 blob fd，语义混乱

实测日志：
    blob res=5 fd_type=1 res_fd=0 fcntl=0    -> dup 66
    blob res=6 fd_type=1 res_fd=0 fcntl=-1   -> 没有有效 fd，reply 无 fd

做法：
    在 main() 最开始，把 0/1/2 三个 fd 用 /dev/null 补齐（缺哪个补哪个）。
    这样后续所有 open/dup 都从 3 开始，不会再和 stdio 抢号码。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "server/main.c")
MARK = "VKR_ENSURE_STD_FDS"

OLD = """#include "render_context.h"
#include "render_server.h\""""

NEW = """#include "render_context.h"
#include "render_server.h"

/* ===== VKR_ENSURE_STD_FDS begin ===== */
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

/* render server 的 stdin 可能被父进程关掉，导致后续 open/dup 总是拿到
 * fd 0，blob 的 fd 就会和 stdio 抢号码、还会在发送前被关掉。
 * 这里把 0/1/2 用 /dev/null 补齐。 */
static void
ensure_std_fds(void)
{
   for (int fd = 0; fd <= 2; fd++) {
      if (fcntl(fd, F_GETFD) >= 0)
         continue;
      const int nfd = open("/dev/null", fd == 0 ? O_RDONLY : O_WRONLY);
      if (nfd < 0)
         break;
      if (nfd != fd) {
         dup2(nfd, fd);
         close(nfd);
      }
   }
}
/* ===== VKR_ENSURE_STD_FDS end ===== */"""

MAIN_OLD = """int
main(int argc, char **argv)
{
   render_log_init();"""

MAIN_NEW = """int
main(int argc, char **argv)
{
   ensure_std_fds(); /* VKR_ENSURE_STD_FDS */
   render_log_init();"""


def patch(old, new, label):
    with open(TARGET, encoding="utf-8") as f:
        s = f.read()
    if new in s:
        print("%s: already applied" % label)
        return True
    if old not in s:
        print("%s: FAIL anchor not found" % label)
        return False
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(s.replace(old, new, 1))
    print("%s: applied" % label)
    return True


ok = patch(OLD, NEW, "include")
ok = patch(MAIN_OLD, MAIN_NEW, "main") and ok
sys.exit(0 if ok else 1)
