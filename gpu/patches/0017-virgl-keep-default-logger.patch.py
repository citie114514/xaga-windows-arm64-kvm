#!/usr/bin/env python3
"""
0017 · 回调为空时不要覆盖 virglrenderer 的默认 logger

背景:
    vkr_renderer_init() 无条件调用
        virgl_log_set_handler(cbs->debug_logger, NULL, NULL);
    QEMU 走 in-process venus 时 cbs->debug_logger 是 NULL，
    于是 log_cb 被设成 NULL，virgl_logv() 直接 return ——
    venus(vkr) 的所有日志全部丢失，宿主侧排查时一片空白。

做法:
    只有当 cbs->debug_logger 非空时才覆盖。这样默认 logger 保留，
    配合 VIRGL_LOG_FILE / VIRGL_LOG_LEVEL=debug 就能落盘。

用法:
    python3 0017-virgl-keep-default-logger.patch.py <virglrenderer 源码根>
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_renderer.c")
MARK = "VKR_KEEP_DEFAULT_LOGGER"

OLD = "   virgl_log_set_handler(cbs->debug_logger, NULL, NULL);"
NEW = """   /* ===== VKR_KEEP_DEFAULT_LOGGER begin =====
    * debug_logger 为 NULL 时不要覆盖默认 logger，否则 vkr_log()
    * 的输出会被整体丢弃（virgl_logv 见到 log_cb == NULL 就 return）。
    */
   if (cbs->debug_logger)
      virgl_log_set_handler(cbs->debug_logger, NULL, NULL);
   /* ===== VKR_KEEP_DEFAULT_LOGGER end ===== */"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()
    if MARK in src:
        print("already applied")
        return 0
    if OLD not in src:
        print("FAIL: anchor not found")
        return 1
    src = src.replace(OLD, NEW, 1)
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
