#!/usr/bin/env python3
"""
0004 · QEMU venus-only 模式：跳过 vrend（GL）

问题:
    Android 上没有可用的 EGL，vrend（virglrenderer 的 GL 翻译器）初始化失败：
        EGL is not supported on this platform
        failed to initialize vrend winsys
        virgl could not be initialized: -1

    而 virglrenderer 内部本来就支持「不要 vrend」：
        /* src/virglrenderer.c:897 */
        if (!state.vrend_initialized && !(flags & VIRGL_RENDERER_NO_VIRGL)) {
            ret = vrend_renderer_init(...);
        }

    但 QEMU 的 venus 分支只设了 VENUS | RENDER_SERVER，没传 NO_VIRGL：
        /* hw/display/virtio-gpu-virgl.c */
        if (virtio_gpu_venus_enabled(g->parent_obj.conf)) {
            flags |= VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER;
        }

    于是 vrend 被强制初始化 → 失败 → 整个 virgl_renderer_init 返回 -1
    → venus 根本没机会起来。

解法:
    加环境变量 QEMU_VENUS_NO_VREND=1，venus 开启时同时设 NO_VIRGL，
    跳过 vrend。默认行为不变（不设环境变量就不生效）。

用法:
    python3 0004-qemu-venus-no-vrend.patch.py <qemu 源码根>
    运行: QEMU_VENUS_NO_VREND=1 ./qemu-system-aarch64 ... -device virtio-gpu-gl-pci,venus=on ...
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu-virgl.c")
MARK = "QEMU_VENUS_NO_VREND"

OLD = """    if (virtio_gpu_venus_enabled(g->parent_obj.conf)) {
        flags |= VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER;
    }"""

NEW = """    if (virtio_gpu_venus_enabled(g->parent_obj.conf)) {
        flags |= VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER;
        /* ===== QEMU_VENUS_NO_VREND begin =====
         * Android 上没有可用 EGL，vrend 初始化必然失败并拖垮整个
         * virgl_renderer_init()。virglrenderer 自己支持用
         * VIRGL_RENDERER_NO_VIRGL 跳过 vrend（见 src/virglrenderer.c:897），
         * 这里用环境变量开关把 venus 跑成纯 venus。
         */
        {
            const char *nv = getenv("QEMU_VENUS_NO_VREND");
            if (nv && *nv && strcmp(nv, "0") != 0) {
                flags |= VIRGL_RENDERER_NO_VIRGL;
            }
        }
        /* ===== QEMU_VENUS_NO_VREND end ===== */
    }"""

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
