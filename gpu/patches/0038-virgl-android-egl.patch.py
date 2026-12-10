#!/usr/bin/env python3
"""
0038 · 让 vrend 的 EGL 路径能在 Android 上编进来（3D 加速的关键一步）

失败现象：
    EGL is not supported on this platform
    failed to initialize vrend winsys

根因在 virglrenderer/meson.build：

    have_egl = gbm_dep.found() and cc.has_header('sys/mman.h', ...)

它把「有 EGL」和「有 gbm」绑死了。Android 有 libEGL.so（原厂实现）
但没有 gbm，于是 HAVE_EPOXY_EGL_H 永远不定义，vrend 的 EGL 路径
（vrend_winsys.c 里 #ifdef HAVE_EPOXY_EGL_H 的两处）根本编不进去。

修法两处：
  1. EGL 的存在性不再依赖 gbm：用 android/log.h 作为 Android 的判据
  2. ENABLE_GBM 仍然只看 gbm_dep.found()，否则会去找 gbm.h 编译失败

改完后 guest 里 GL_RENDERER = "virgl (Mali-G610 MC6)"，
GLES 3.1，glClear 无错误 —— 3D 加速真正可用。

用法:
    python3 0038-virgl-android-egl.patch.py <virglrenderer 源码根>
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "meson.build")
MARK = "VKR_ANDROID_EGL"

OLD = """         have_egl = gbm_dep.found() and cc.has_header('sys/mman.h', required: require_egl)
         conf_data.set('ENABLE_GBM', have_egl)

         if have_egl
            conf_data.set('ENABLE_GBM_ALLOCATION', 1)
         endif"""

NEW = """         # ===== VKR_ANDROID_EGL begin =====
         # Android 有 EGL(libEGL.so) 但没有 gbm。原来这里把两者绑死，
         # 导致 HAVE_EPOXY_EGL_H 永不定义、vrend 的 EGL 路径编不进来
         # （现象：EGL is not supported on this platform）。
         have_egl = (gbm_dep.found() or cc.has_header('android/log.h')) and cc.has_header('sys/mman.h', required: require_egl)
         # ENABLE_GBM 必须只看 gbm 是否存在，否则会去找 gbm.h 编译失败
         conf_data.set('ENABLE_GBM', gbm_dep.found())

         if gbm_dep.found()
            conf_data.set('ENABLE_GBM_ALLOCATION', 1)
         endif
         # ===== VKR_ANDROID_EGL end ====="""


def main():
    with open(TARGET, encoding="utf-8") as f:
        s = f.read()
    if MARK in s:
        print("already applied")
        return 0
    if OLD not in s:
        print("FAIL: anchor not found")
        return 1
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(s.replace(OLD, NEW, 1))
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
