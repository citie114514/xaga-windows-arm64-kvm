#!/usr/bin/env python3
"""
0015 · 立即完成 fence 时只处理非 venus 条目（修正 0009/0012）

背景:
    0009 为了修 EDK2 死等 fence，在命令入队后直接调用
    virtio_gpu_process_fenceq()。0012 把这次调用限制成"只有非
    venus 命令才触发"，但**没有改被调用的函数本身**。

问题:
    virtio_gpu_process_fenceq() 会把整个 fenceq 里**所有**条目
    一次性完成，其中也包括带 VIRTIO_GPU_FLAG_INFO_RING_IDX 的
    venus fence。也就是说，只要期间来一条普通 2D 命令（光标、
    framebuffer 刷新），排队中的 venus fence 就会被提前"完成"，
    guest 会以为主机已经处理完 → 后续 vkQueueWaitIdle /
    vkDeviceWaitIdle 拿到损坏的 reply stream，表现为
    VK_ERROR_OUT_OF_HOST_MEMORY。

解法:
    新增 virtio_gpu_process_fenceq_2d()，跳过 RING_IDX 条目，
    0009/0012 的立即完成路径改用它。venus fence 交回
    vkr_context_submit_fence / retire_fence 的正常路径。

用法:
    python3 0015-qemu-venus-fenceq-2d-only.patch.py <qemu 源码根>
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu.c")
MARK = "QEMU_VENUS_FENCEQ_2D_ONLY"

NEW_FN = """/* ===== QEMU_VENUS_FENCEQ_2D_ONLY begin =====
 * 只完成不带 VIRTIO_GPU_FLAG_INFO_RING_IDX 的 fence。
 * venus 命令用自己的 ring，fence 必须由真实 GPU 工作完成，
 * 提前完成会让 guest 的 vkDeviceWaitIdle 拿到错乱的 reply。
 */
static void virtio_gpu_process_fenceq_2d(VirtIOGPU *g)
{
    struct virtio_gpu_ctrl_command *cmd, *tmp;

    QTAILQ_FOREACH_SAFE(cmd, &g->fenceq, next, tmp) {
        if (cmd->cmd_hdr.flags & VIRTIO_GPU_FLAG_INFO_RING_IDX) {
            continue;
        }
        trace_virtio_gpu_fence_resp(cmd->cmd_hdr.fence_id);
        virtio_gpu_ctrl_response_nodata(g, cmd, VIRTIO_GPU_RESP_OK_NODATA);
        QTAILQ_REMOVE(&g->fenceq, cmd, next);
        g_free(cmd);
        g->inflight--;
        if (virtio_gpu_stats_enabled(g->parent_obj.conf)) {
            trace_virtio_gpu_dec_inflight_fences(g->inflight);
        }
    }
}
/* ===== QEMU_VENUS_FENCEQ_2D_ONLY end ===== */

"""

ANCHOR_FN = "static void virtio_gpu_process_fenceq(VirtIOGPU *g)\n{\n"
ANCHOR_DECL = "static void virtio_gpu_process_fenceq(VirtIOGPU *g);\n"
DECL_NEW = ANCHOR_DECL + "static void virtio_gpu_process_fenceq_2d(VirtIOGPU *g);\n"

# 0009/0012 里的立即完成调用点
CALL_OLD = """                if (nv && *nv && strcmp(nv, "0") != 0 &&
                    !(cmd->cmd_hdr.flags & VIRTIO_GPU_FLAG_INFO_RING_IDX)) {
                    virtio_gpu_process_fenceq(g);
                }"""
CALL_NEW = """                if (nv && *nv && strcmp(nv, "0") != 0 &&
                    !(cmd->cmd_hdr.flags & VIRTIO_GPU_FLAG_INFO_RING_IDX)) {
                    virtio_gpu_process_fenceq_2d(g);
                }"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()

    if MARK in src:
        print("already applied (marker present)")
        return 0

    if ANCHOR_DECL not in src:
        print("FAIL: forward declaration anchor not found")
        return 1
    if CALL_OLD not in src:
        print("FAIL: 0009/0012 call site not found")
        return 1
    if ANCHOR_FN not in src:
        print("FAIL: function anchor not found")
        return 1

    src = src.replace(ANCHOR_DECL, DECL_NEW, 1)
    src = src.replace(ANCHOR_FN, NEW_FN + ANCHOR_FN, 1)
    src = src.replace(CALL_OLD, CALL_NEW, 1)

    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
