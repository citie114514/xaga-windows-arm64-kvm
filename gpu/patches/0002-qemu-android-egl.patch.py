#!/usr/bin/env python3
"""
0002 · QEMU 加 Android EGL 初始化路径

问题:
    ui/egl-helpers.c 的 egl_init() 只有两条路径：
        #ifdef WIN32          -> qemu_egl_init_dpy_win32()
        #elif defined(CONFIG_GBM) -> egl_rendernode_init()  (需要 /dev/dri)
    Android 两者都没有，所以 qemu_egl_rn_ctx 永远 NULL，
    报 "egl: not available on this platform"。

    没有 GL 显示后端 → virtio-gpu-gl-pci 的 venus=on 无法启用
    → KVM 上的 GPU 加速走不通。

实测依据（2026-12-07，xaga / Android 15）:
    eglGetDisplay(EGL_DEFAULT_DISPLAY) = 0xb40000747e307110
    eglInitialize OK: 1.4
    VENDOR = Android
    VERSION = 1.4 Android META-EGL
    → Android 的默认 display 可用，只是 QEMU 没走这条路径

解法:
    加 #elif defined(__ANDROID__) 分支，用 EGL_DEFAULT_DISPLAY
    （Android 的 libEGL 是 META-EGL/ANGLE，DEFAULT 就是 surfaceless）。

用法:
    python3 0002-qemu-android-egl.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "ui/egl-helpers.c")

MARK = "QEMU_ANDROID_EGL"

ANDROID_FUNC = r'''
/* ===== QEMU_ANDROID_EGL begin =====
 * Android 的 libEGL（META-EGL / ANGLE）没有 /dev/dri，也不支持 Mesa 的
 * EGL_PLATFORM_SURFACELESS_MESA。但 eglGetDisplay(EGL_DEFAULT_DISPLAY)
 * 是可用的（实测 1.4 Android META-EGL）。
 *
 * 这里按 Windows 分支的形状写：先用 DEFAULT display 初始化，再建上下文。
 * 与 win32 一样优先 GL ES，因为 Android 的驱动只保证 GLES。
 */
#ifdef __ANDROID__
int qemu_egl_init_dpy_android(EGLNativeDisplayType dpy, DisplayGLMode mode)
{
    /* Android 的 EGL 只保证 GLES；强制 ES 模式避免要桌面 GL */
    if (mode == DISPLAY_GL_MODE_ON) {
        mode = DISPLAY_GL_MODE_ES;
    }

    if (qemu_egl_init_dpy(dpy, 0, mode) < 0) {
        return -1;
    }
    return 0;
}
#endif
/* ===== QEMU_ANDROID_EGL end ===== */
'''

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0

    # 1) 在 egl_init 之前插入 Android 函数
    anchor = "bool egl_init(const char *rendernode, DisplayGLMode mode, Error **errp)"
    if anchor not in src:
        print("ERROR: 找不到 egl_init")
        return 1
    src = src.replace(anchor, ANDROID_FUNC + "\n" + anchor, 1)

    # 2) 在 #elif defined(CONFIG_GBM) 之前插入 Android 分支
    old = """#elif defined(CONFIG_GBM)
    if (egl_rendernode_init(rendernode, mode) < 0) {
        error_setg(errp, "egl: render node init failed");
        return false;
    }
#endif"""
    new = """#elif defined(__ANDROID__)
    /* Android: 用 EGL_DEFAULT_DISPLAY（META-EGL/ANGLE 的 surfaceless） */
    if (qemu_egl_init_dpy_android(EGL_DEFAULT_DISPLAY, mode) < 0) {
        error_setg(errp, "egl: android init failed");
        return false;
    }
    qemu_egl_rn_ctx = qemu_egl_init_ctx();
    if (!qemu_egl_rn_ctx) {
        error_setg(errp, "egl: android egl_init_ctx failed");
        return false;
    }
#elif defined(CONFIG_GBM)
    if (egl_rendernode_init(rendernode, mode) < 0) {
        error_setg(errp, "egl: render node init failed");
        return false;
    }
#endif"""
    if old not in src:
        print("ERROR: 找不到 CONFIG_GBM 分支")
        return 1
    src = src.replace(old, new, 1)

    # 3) 放宽 qemu_egl_init_dpy 的条件编译守卫
    #    原本是 #if defined(CONFIG_X11) || defined(CONFIG_GBM) || defined(WIN32)
    #    Android 三者都没有，函数根本不被编译
    guards = [
        ("#if defined(CONFIG_X11) || defined(CONFIG_GBM) || defined(WIN32)",
         "#if defined(CONFIG_X11) || defined(CONFIG_GBM) || defined(WIN32) || defined(__ANDROID__)"),
        ("#if defined(CONFIG_X11) || defined(CONFIG_GBM)",
         "#if defined(CONFIG_X11) || defined(CONFIG_GBM) || defined(__ANDROID__)"),
    ]
    for old_g, new_g in guards:
        if old_g in src:
            src = src.replace(old_g, new_g)
            print("  guard widened:", new_g[:60])

    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
