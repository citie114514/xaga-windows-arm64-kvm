#!/usr/bin/env python3
"""
0006 · venus-only 时不要公布 VIRGL / VIRGL2 capset

现象:
    0004 + 0005 之后 virgl_render_server 成功起来，但 guest 卡在极早期：
        QEMU read_bytes 只有 24 KB（正常启动那次读了 51 MB）
        串口: VirtioGpuSendCommandWithReply: Request=0x103 Response=0x1203

    0x103 = VIRTIO_GPU_CMD_GET_CAPSET
    0x1203 = VIRGL_ERROR_CTX_ILLEGAL_CMD

根因:
    hw/display/virtio-gpu-virgl.c 的 virtio_gpu_virgl_get_capsets() 里：

        /* VIRGL is always supported. */
        virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VIRGL);
        virgl_renderer_get_cap_set(VIRTIO_GPU_CAPSET_VIRGL2, ...);
        if (capset_max_ver)
            virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VIRGL2);

    VIRGL capset 是**无条件**公布的。但我们设了 VIRGL_RENDERER_NO_VIRGL，
    vrend 根本没初始化，所以 guest 一查 virgl capset 就拿到 ILLEGAL_CMD，
    EDK2 的 VirtioGpu 驱动于是卡在那里重试，boot 推进不下去。

解法:
    QEMU_VENUS_NO_VREND=1 时不公布 VIRGL / VIRGL2，只留 VENUS。
    guest 就不会去碰 virgl 上下文。

用法:
    python3 0006-qemu-venus-capsets.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu-virgl.c")
MARK = "QEMU_VENUS_ONLY_CAPSETS"

OLD = """    /* VIRGL is always supported. */
    virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VIRGL);

    virgl_renderer_get_cap_set(VIRTIO_GPU_CAPSET_VIRGL2,
                               &capset_max_ver,
                               &capset_max_size);
    if (capset_max_ver) {
        virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VIRGL2);
    }"""

NEW = """    /* ===== QEMU_VENUS_ONLY_CAPSETS begin =====
     * venus-only 时 vrend 没初始化，公布 VIRGL capset 会让 guest
     * （尤其 EDK2 的 VirtioGpu 驱动）去查它并拿到 ILLEGAL_CMD，
     * 然后卡在重试里，boot 推进不下去。
     */
    {
        const char *nv = getenv("QEMU_VENUS_NO_VREND");
        bool venus_only = nv && *nv && strcmp(nv, "0") != 0;

        if (!venus_only) {
            /* VIRGL is always supported. */
            virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VIRGL);

            virgl_renderer_get_cap_set(VIRTIO_GPU_CAPSET_VIRGL2,
                                       &capset_max_ver,
                                       &capset_max_size);
            if (capset_max_ver) {
                virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VIRGL2);
            }
        }
    }
    /* ===== QEMU_VENUS_ONLY_CAPSETS end ===== */"""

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
