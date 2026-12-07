# 关键发现：QEMU 在 Android 上无法启用 GL 显示后端

> 2026-12-07 实测。这是「KVM + venus」路线的真实障碍，记下来避免重复踩。

---

## 现象

```
$ qemu-system-aarch64 -accel kvm -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M \
    -display egl-headless,gl=on
qemu-system-aarch64: egl: not available on this platform
```

## 根因（源码级）

`ui/egl-helpers.c` 的 `egl_init()` 只有两条初始化路径：

```c
bool egl_init(const char *rendernode, DisplayGLMode mode, Error **errp)
{
    ...
#ifdef WIN32
    if (qemu_egl_init_dpy_win32(EGL_DEFAULT_DISPLAY, mode) < 0) { ... }
    qemu_egl_rn_ctx = qemu_egl_init_ctx();
#elif defined(CONFIG_GBM)
    if (egl_rendernode_init(rendernode, mode) < 0) { ... }
#endif

    if (!qemu_egl_rn_ctx) {
        error_setg(errp, "egl: not available on this platform");   /* ← 我们撞在这里 */
        return false;
    }
    ...
}
```

- **Windows** 走 `qemu_egl_init_dpy_win32()`
- **Linux** 走 `CONFIG_GBM`（需要 `/dev/dri/renderD*`）
- **Android 两者都没有** → `qemu_egl_rn_ctx` 永远 NULL

## 为什么不是配置问题

我们的编译配置是对的：

```
CONFIG_OPENGL  已定义
CONFIG_GBM     未定义（Android 没有 gbm）
epoxy/egl.h    检查通过
```

即使把 `CONFIG_GBM` 打开也没用——Android 没有 DRM render node，`egl_rendernode_init()` 会失败。

## 这意味着什么

`virtio-gpu-gl-pci` 的 `venus=on` **要求一个 GL 显示后端**（QEMU 的设计：GL 上下文由显示后端持有，virglrenderer 复用它）。Android 上没有这条路径，所以：

- ❌ `-display egl-headless,gl=on` —— 撞上述代码
- ❌ `-display none` + `venus=on` —— 报 "display backend does not have OpenGL support"
- ❌ 加 `-vnc` —— VNC 后端不支持 GL

## 三条可能的出路

### ① 给 QEMU 打补丁，加 Android 的 EGL 初始化路径

在 `egl_init()` 里加一个 `#elif defined(__ANDROID__)` 分支，用 Android 的 EGL surfaceless 平台：

```c
#elif defined(__ANDROID__)
    /* Android: 用 EGL_PLATFORM_SURFACELESS_MESA 或 ANGLE */
    qemu_egl_display = eglGetPlatformDisplay(EGL_PLATFORM_SURFACELESS_MESA,
                                             EGL_DEFAULT_DISPLAY, NULL);
    if (qemu_egl_display == EGL_NO_DISPLAY) { ... }
    if (!eglInitialize(qemu_egl_display, NULL, NULL)) { ... }
    qemu_egl_rn_ctx = qemu_egl_init_ctx();
#endif
```

**难度**：中等。但 Android 的 `libEGL.so` 是否支持 `EGL_PLATFORM_SURFACELESS_MESA` 需要实测。厂商 Mali 的 EGL 实现可能只支持 `EGL_PLATFORM_ANDROID`（需要 Surface）。

### ② 绕过 GL，直接用 virglrenderer 的 venus（不经 QEMU 的 GL 后端）

QEMU 的 `virtio-gpu-virgl.c` 调 `virgl_renderer_init()`。如果我们能让它以「venus-only、无 GL」模式初始化，就不需要 QEMU 的 EGL。

virglrenderer 的 `virgl_renderer_init(flags)` 里，`VIRGL_RENDERER_USE_EGL` 和 venus 是分开的 flag。理论上可以只开 venus。

**难点**：QEMU 的代码路径强制要求 `display_opengl = 1`，这个检查在 `virtio_gpu_gl_init()` 里。

### ③ 换用 virgl 而不是 venus

`virtio-gpu-gl-pci` 不设 `venus=on` 时走 virgl（GL 翻译），同样需要 GL 后端。**一样撞墙**。

### ④ 用 VNC 的 2D 路径（放弃 3D）

`-device virtio-gpu-pci`（不带 `-gl`）+ `-vnc`。这是纯 2D，**没有 GPU 加速**，但能跑。

## 当前建议

先做 ①：给 QEMU 加 Android EGL 分支。这是唯一能达成「KVM + GPU 加速」目标的路径。

如果 Android 的 EGL 不支持 surfaceless，则退到 ④，并把 GPU 加速留给：
- 路线 A（vmvga，QEMU 宿主侧 DXVK，不需要 QEMU 的 GL 后端）
- 或者等上游 QEMU 支持 Android

## 附：已确认可用的部分

| 组件 | 状态 |
|---|---|
| QEMU 11.1.2 在 Android 运行 | ✅ |
| `venus=<bool>` 参数存在 | ✅ |
| `egl-headless` 后端存在 | ✅（但 gl=on 失败）|
| KVM 可用 | ✅ |
| venus server 运行 | ✅ |
| PanVK | ✅ 41/41 |
