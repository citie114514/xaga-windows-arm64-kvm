#!/usr/bin/env python3
"""
0016 · 把 venus(vkr) 的日志接到 QEMU 的 stderr

背景:
    virgl_renderer_init() 里 vkr_renderer_init() 会调用
    virgl_log_set_handler(cbs->debug_logger, ...)。QEMU 的
    virtio_gpu_3d_cbs 没填 debug_logger（NULL），于是
    vkr_log() 全部被丢弃 —— 排查 venus 问题时宿主侧一片空白。

做法:
    给 virtio_gpu_3d_cbs 加一个 debug_logger，直接 fprintf 到 stderr。
    QEMU 的 stderr 已经重定向到 /data/local/tmp/vm/*.log，所以日志
    天然可读。配合 VIRGL_LOG_LEVEL=debug 可以看到 INFO 级别的 vkr 消息。

用法:
    python3 0016-qemu-venus-debug-logger.patch.py <qemu 源码根>
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu-virgl.c")
MARK = "QEMU_VENUS_DEBUG_LOGGER"

FUNC = """/* ===== QEMU_VENUS_DEBUG_LOGGER begin =====
 * QEMU 没给 virglrenderer 传 debug_logger，vkr_log() 的日志全被丢掉。
 * 这里补上，让 venus 宿主侧的错误能进 QEMU 的 stderr。
 */
static void virtio_gpu_3d_debug_logger(enum virgl_log_level_flags log_level,
                                       const char *message, void *user_data)
{
    (void)log_level;
    (void)user_data;
    fprintf(stderr, "venus: %s\\n", message);
}
/* ===== QEMU_VENUS_DEBUG_LOGGER end ===== */

"""

ANCHOR_STRUCT = "static struct virgl_renderer_callbacks virtio_gpu_3d_cbs = {\n"
ANCHOR_FIELD = "    .write_fence         = virgl_write_fence,\n"
NEW_FIELD = ANCHOR_FIELD + "    .debug_logger        = virtio_gpu_3d_debug_logger,\n"


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()

    if MARK in src:
        print("already applied (marker present)")
        return 0
    if ANCHOR_STRUCT not in src:
        print("FAIL: struct anchor not found")
        return 1
    if ANCHOR_FIELD not in src:
        print("FAIL: field anchor not found")
        return 1

    src = src.replace(ANCHOR_STRUCT, FUNC + ANCHOR_STRUCT, 1)
    src = src.replace(ANCHOR_FIELD, NEW_FIELD, 1)

    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
