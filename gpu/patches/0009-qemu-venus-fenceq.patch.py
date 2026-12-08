#!/usr/bin/env python3
"""
0009 · venus-only 时命令入队后立即完成 fence（真正修复固件卡死）

0008 的教训:
    在 virtio_gpu_virgl_process_cmd() 里调 virgl_write_fence() 是无效的，
    因为那条命令此时**还没进 fenceq**：

        /* virtio-gpu.c: virtio_gpu_process_cmdq() */
        vgc->process_cmd(g, cmd);          ← 0008 在这里调用，fenceq 还是空的
        ...
        if (!cmd->finished) {
            QTAILQ_INSERT_TAIL(&g->fenceq, cmd, next);   ← 之后才入队
        }

    所以 virgl_write_fence 遍历 fenceq 什么也找不到。

解法:
    在入队之后调用 virtio_gpu_process_fenceq()，它会：
        trace_virtio_gpu_fence_resp(...)
        virtio_gpu_ctrl_response_nodata(g, cmd, VIRTIO_GPU_RESP_OK_NODATA);
        从 fenceq 移除并释放

    venus-only 下没有真正的异步 GPU 工作，立即完成语义正确。

用法:
    python3 0009-qemu-venus-fenceq.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu.c")
MARK = "QEMU_VENUS_FENCEQ"

FWD = """/* ===== QEMU_VENUS_FENCEQ: 前置声明 ===== */
static void virtio_gpu_process_fenceq(VirtIOGPU *g);
/* ===== QEMU_VENUS_FENCEQ end ===== */

"""

ANCHOR = "void virtio_gpu_process_cmdq(VirtIOGPU *g)"

OLD = """        if (!cmd->finished) {
            QTAILQ_INSERT_TAIL(&g->fenceq, cmd, next);
            g->inflight++;
            if (virtio_gpu_stats_enabled(g->parent_obj.conf)) {
                if (g->stats.max_inflight < g->inflight) {
                    g->stats.max_inflight = g->inflight;
                }
                trace_virtio_gpu_inc_inflight_fences(g->inflight);
            }
        } else {"""

NEW = """        if (!cmd->finished) {
            QTAILQ_INSERT_TAIL(&g->fenceq, cmd, next);
            g->inflight++;
            if (virtio_gpu_stats_enabled(g->parent_obj.conf)) {
                if (g->stats.max_inflight < g->inflight) {
                    g->stats.max_inflight = g->inflight;
                }
                trace_virtio_gpu_inc_inflight_fences(g->inflight);
            }
            /* ===== QEMU_VENUS_FENCEQ begin =====
             * venus-only 下 vrend 没初始化，virgl_renderer_create_fence()
             * 永远返回 EINVAL，fence 永不完成 —— EDK2 固件因此死等。
             * 入队后立即完成，语义上没有问题（没有真实异步 GPU 工作）。
             */
            {
                const char *nv = getenv("QEMU_VENUS_NO_VREND");
                if (nv && *nv && strcmp(nv, "0") != 0) {
                    virtio_gpu_process_fenceq(g);
                }
            }
            /* ===== QEMU_VENUS_FENCEQ end ===== */
        } else {"""

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0
    if ANCHOR not in src:
        print("ERROR: process_cmdq anchor not found")
        return 1
    if OLD not in src:
        print("ERROR: enqueue anchor not found")
        return 1
    src = src.replace(ANCHOR, FWD + ANCHOR, 1)
    src = src.replace(OLD, NEW, 1)
    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
