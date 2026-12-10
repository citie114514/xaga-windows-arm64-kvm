#!/usr/bin/env python3
"""
0031 · AHB 导出的 fd 强制 dup 到高位（>=64）

实测：即使 0030 在启动时补齐了 0/1/2，导出时 fd 0 仍然是空闲的
（被后续某个 close 又放掉了），于是 `os_dupfd_cloexec()` 还是返回 0：

    blob res=5 fd_type=1 res_fd=0 fcntl=0
    blob res=6 fd_type=1 res_fd=0 fcntl=-1   <- 发送时 0 已被关，fd 传不出去

做法：`vkr_ahb_get_fd()` 里改用 `fcntl(old, F_DUPFD_CLOEXEC, 64)`，
一步到位拿高位 fd，不再依赖「最小空闲 fd」的分配策略。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_FD_HIGH"

OLD = """   const int fd = os_dupfd_cloexec(nh->data[0]);
   if (fd < 0) {
      vkr_log("AHB fd dup for export failed: %s", strerror(errno));
      return -1;
   }
   return fd;"""

NEW = """   /* ===== VKR_AHB_FD_HIGH begin =====
    * 不能用 os_dupfd_cloexec：它会拿「最小空闲 fd」，而 render server 里
    * fd 0 常常是空闲的，于是 blob 的 fd 落到 0 上，之后又被别处 close，
    * 发送时就成了无效 fd。直接 dup 到 >=64，避开 stdio 和常见占用。
    */
   const int fd = fcntl(nh->data[0], F_DUPFD_CLOEXEC, 64);
   if (fd < 0) {
      vkr_log("AHB fd dup for export failed: %s", strerror(errno));
      return -1;
   }
   vkr_log("AHB export fd %d -> %d", nh->data[0], fd);
   return fd;
   /* ===== VKR_AHB_FD_HIGH end ===== */"""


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
