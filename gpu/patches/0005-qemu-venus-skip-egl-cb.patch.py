#!/usr/bin/env python3
"""
0005 · venus-only 时不注册 get_egl_display 回调

背景（承接 0004）:
    0004 让 venus 模式带上 VIRGL_RENDERER_NO_VIRGL，跳过了 virglrenderer 里
    「主 vrend 初始化」那一处（src/virglrenderer.c:897）。

    但 virglrenderer 还有**第二段** winsys 初始化，它没有 NO_VIRGL 保护：

        /* src/virglrenderer.c */
        if (!state.winsys_initialized && !state.external_winsys_initialized &&
            state.cbs && state.cbs->version >= 4 && state.cbs->get_egl_display) {
            egl_display = state.cbs->get_egl_display(cookie);
            ret = vrend_winsys_init_external(egl_display);
            if (ret) {
                virgl_error("failed to initialize vrend winsys");   /* ← 我们撞这里 */
                goto fail;
            }
        }

    触发条件正是 QEMU 这段：
        if (qemu_egl_display) {
            virtio_gpu_3d_cbs.version = 4;
            virtio_gpu_3d_cbs.get_egl_display = virgl_get_egl_display;
        }

    0002 的 Android EGL 补丁让 qemu_egl_display 非空，于是回调被注册，
    virglrenderer 拿去调 vrend_winsys_init_external → Android 的 META-EGL/ANGLE
    缺 vrend 要的扩展 → 失败 → 整个 init 返回 -1 → venus 起不来。

解法:
    QEMU_VENUS_NO_VREND=1 时不注册 get_egl_display（置 NULL），
    virglrenderer 的第二段就会被整个跳过。
    version 仍保持 4，fence 回调照常（venus 需要）。

用法:
    python3 0005-qemu-venus-skip-egl-cb.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu-virgl.c")
MARK = "QEMU_VENUS_SKIP_EGL_CB"

OLD = """    if (qemu_egl_display) {
        virtio_gpu_3d_cbs.version = 4;
        virtio_gpu_3d_cbs.get_egl_display = virgl_get_egl_display;"""

NEW = """    if (qemu_egl_display) {
        virtio_gpu_3d_cbs.version = 4;
        /* ===== QEMU_VENUS_SKIP_EGL_CB begin =====
         * virglrenderer 第二段 winsys 初始化（无 NO_VIRGL 保护）的触发条件就是
         * cbs->version >= 4 && cbs->get_egl_display 非空。venus-only 模式下
         * 不注册它，让那段整体跳过，否则会调 vrend_winsys_init_external 失败。
         */
        {
            const char *nv = getenv("QEMU_VENUS_NO_VREND");
            if (!(nv && *nv && strcmp(nv, "0") != 0)) {
                virtio_gpu_3d_cbs.get_egl_display = virgl_get_egl_display;
            }
        }
        /* ===== QEMU_VENUS_SKIP_EGL_CB end ===== */"""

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
