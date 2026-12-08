#!/usr/bin/env python3
"""
0007 · venus-only 时不对 guest 公布 RESOURCE_BLOB 特性

现象:
    用 monitor 抓 guest 寄存器，PC 固定在 0x6fdf74a8：
        0x6fdf74a8:  d53be040  mrs x0, cntvct_el0
        0x6fdf74ac:  d65f03c0  ret
        0x6fdf74b0:  "Metr" ... "omonEdexASSERT" ...
    该地址在 768MB RAM 顶端，而 EDK2 的 DXE 会重定位到高内存 ——
    **卡住的是 UEFI 固件，不是 guest 内核**。内核根本没机会运行。

    EDK2 在忙等（反复读 cntvct_el0 计时），说明它在等一个永远不来的
    virtio-gpu 命令响应。

怀疑:
    blob=on 让 QEMU 公布 VIRTIO_GPU_F_RESOURCE_BLOB。较新的 EDK2
    VirtioGpu 驱动会尝试 blob 资源，而 venus-only 路径（vrend 已跳过）
    处理不了，固件就卡在等响应。

解法:
    QEMU_VENUS_NO_VREND=1 时，不向 guest 公布 RESOURCE_BLOB 特性，
    但保留 hostmem 配置（venus 内部仍然需要）。

    注意：这是实验性补丁，目的是验证「固件卡在 blob」这个假设。

用法:
    python3 0007-qemu-venus-hide-blob.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu-base.c")
MARK = "QEMU_VENUS_HIDE_BLOB"

OLD = """    if (virtio_gpu_blob_enabled(g->conf)) {
        features |= (1 << VIRTIO_GPU_F_RESOURCE_BLOB);
    }"""

NEW = """    /* ===== QEMU_VENUS_HIDE_BLOB begin =====
     * venus-only 时 vrend 没初始化，blob 资源处理不了。
     * 较新的 EDK2 会尝试 blob 并卡在等响应（实测 PC 固定在
     * GetPerformanceCounter 忙等循环里）。这里不公布该特性。
     */
    {
        const char *nv = getenv("QEMU_VENUS_NO_VREND");
        bool hide_blob = nv && *nv && strcmp(nv, "0") != 0;

        if (virtio_gpu_blob_enabled(g->conf) && !hide_blob) {
            features |= (1 << VIRTIO_GPU_F_RESOURCE_BLOB);
        }
    }
    /* ===== QEMU_VENUS_HIDE_BLOB end ===== */"""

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
