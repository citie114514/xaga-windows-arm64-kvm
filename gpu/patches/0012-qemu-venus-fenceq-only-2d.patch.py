#!/usr/bin/env python3
"""
0012 · 立即完成 fence 只对非 venus 命令生效（修正 0009）

背景:
    0009 在命令入队后立即调用 virtio_gpu_process_fenceq()，解决了 EDK2
    固件死等 fence 的问题。但那个改动是**无条件**的。

问题:
    venus 命令（带 VIRTIO_GPU_FLAG_INFO_RING_IDX）用的是自己的 ring，
    靠 fence 来判断主机何时真正处理完。0009 把它们也立即完成，
    等于告诉 guest "已经处理完了"，而实际上主机还没处理。

    结果：guest 侧 vkQueueSubmit 成功但 vkQueueWaitIdle /
    vkCreateFence 全部返回 VK_ERROR_OUT_OF_HOST_MEMORY (-1)。

    vkmark 的 vk::Device::waitIdle 报 OutOfHostMemory 也是同一个原因。

解法:
    只在命令**不带** VIRTIO_GPU_FLAG_INFO_RING_IDX 时才立即完成 fence。
    这样：
      - EDK2 / 2D 命令（无 ring_idx）→ 立即完成，固件不再卡
      - venus 命令（有 ring_idx）→ 走正常的 vkr fence 路径

用法:
    python3 0012-qemu-venus-fenceq-only-2d.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu.c")
MARK = "QEMU_VENUS_FENCEQ_ONLY_2D"

OLD = """            /* ===== QEMU_VENUS_FENCEQ begin =====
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
            /* ===== QEMU_VENUS_FENCEQ end ===== */"""

NEW = """            /* ===== QEMU_VENUS_FENCEQ_ONLY_2D begin =====
             * venus-only 下 vrend 没初始化，virgl_renderer_create_fence()
             * 永远返回 EINVAL，fence 永不完成 —— EDK2 固件因此死等。
             *
             * 但 venus 命令（带 VIRTIO_GPU_FLAG_INFO_RING_IDX）用的是自己的
             * ring，必须靠真实 fence 判断主机处理进度。无条件立即完成会让
             * guest 侧 vkQueueWaitIdle / vkCreateFence 返回
             * VK_ERROR_OUT_OF_HOST_MEMORY。
             *
             * 所以只对非 venus 命令立即完成。
             */
            {
                const char *nv = getenv("QEMU_VENUS_NO_VREND");
                if (nv && *nv && strcmp(nv, "0") != 0 &&
                    !(cmd->cmd_hdr.flags & VIRTIO_GPU_FLAG_INFO_RING_IDX)) {
                    virtio_gpu_process_fenceq(g);
                }
            }
            /* ===== QEMU_VENUS_FENCEQ_ONLY_2D end ===== */"""

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0
    if OLD not in src:
        print("ERROR: anchor not found")
        return 1
    src = src.replace(OLD, NEW, 1)
    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
