# GPU 加速进度（诚实版）

> 最后更新：**2026-12-10**（上一版 2026-12-07）
>
> **本文严格区分「已实测」与「待验证」。** 写代码很容易，把没验证的说成验证过才是害人。

---

## 一句话现状

**三条路线，两条已通：**
- **Vulkan + root**（PanVK）→ ✅ vkcube 跑过
- **OpenGL + 无 root**（厂商 Mali + vrend）→ ✅ **2026-12-10 新打通**，有桌面、有跑分、有截图
- **Vulkan + 无 root**（厂商 Mali + venus）→ ❌ 被厂商驱动的 dma_buf 限制堵死

---

## 三条路线对照（核心表）

| | **① Vulkan + root** | **② OpenGL + 无 root** | **③ Vulkan + 无 root** |
|---|---|---|---|
| 宿主 GPU 驱动 | PanVK（Mesa 开源，需 `/dev/mali0`） | 厂商 Mali（`libGLES_mali.so`） | 厂商 Mali |
| 需要 root | **是** | **否** | 否 |
| 渲染后端 | venus → PanVK | vrend → EGL → Mali GLES | venus → Mali |
| guest API | Vulkan 1.1.177 | **GL 2.1 / GLES 3.1** | Vulkan（目标） |
| 状态 | ✅ **已通**（2026-12-07） | ✅ **已通**（2026-12-10） | ❌ 堵死 |
| 证据 | `vkcube: Selected GPU 0: Virtio-GPU Venus (Mali-G610 MC6)` | glmark2 **412 分**、A/B 快 25–100×、neverball 渲染正常 | — |
| 能跑 | Vulkan 应用 | GL/GLES 应用、老游戏、wined3d D3D9 | — |
| DXVK | 受限于 apiVersion 1.1 | 不适用 | 本可，但路堵了 |

**为什么 ③ 堵死**：厂商 Mali 驱动**只能 import dma-buf，不能 export**
（`features=0x4` 只有 DEDICATED_ONLY，`exportFromImported=0x0`）。
venus 需要宿主提供 GPU 可导入的 buffer，三条子路径全断：
- DMABUF 导出 → 驱动不支持
- OPAQUE 导出 → 需要 `-Dminigbm_allocation=true`，Android 没 gbm
- AHB 外部分配 → 分配成功但 Mali 拒绝导入（`vkAllocateMemory` 返回 -2）

而 PanVK advertise 了 `VK_EXT_external_memory_dma_buf`，**能导出** —— 这就是 ① 能通而 ③ 不通的根本原因。

---

## 路线 ②（新，无 root OpenGL）—— 2026-12-10 实测

### 完整链路

```
guest GL 应用
  → Mesa virgl 驱动
    → virtio-gpu（+virgl）
      → QEMU virglrenderer vrend
        → EGL（Android libEGL → Mali）
          → Mali-G610 MC6
```

### 关键修复：一个被 gbm 绑死的构建判断

失败现象只有一句 `EGL is not supported on this platform`。

根因在 `virglrenderer/meson.build`：

```meson
have_egl = gbm_dep.found() and cc.has_header('sys/mman.h', ...)
```

**它把「有 EGL」和「有 gbm」绑死了。** Android 有 `libEGL.so`（原厂实现）
但**没有 gbm**，于是 `HAVE_EPOXY_EGL_H` 永远不定义，vrend 的 EGL 路径
根本编不进去。

修法（两处，见 `patches/0038`）：

```meson
# 1) EGL 的存在性不再依赖 gbm
have_egl = (gbm_dep.found() or cc.has_header('android/log.h')) and cc.has_header('sys/mman.h', ...)
# 2) ENABLE_GBM 仍只看 gbm 本身（否则会去找 gbm.h 编译失败）
conf_data.set('ENABLE_GBM', gbm_dep.found())
```

### guest 侧还需要 surfaceless 平台

无头环境没有默认 display，`eglGetDisplay(EGL_DEFAULT_DISPLAY)` 返回
`EGL_NOT_INITIALIZED`。必须用 `eglGetPlatformDisplayEXT(EGL_PLATFORM_SURFACELESS_MESA, ...)`。

### 实测数据

```
GL_RENDERER : virgl (Mali-G610 MC6)
GL_VERSION  : OpenGL ES 3.1 Mesa 25.2.8
glmark2 Score: 412          （320×240，DRM 后端）
A/B 对照    : virgl 393 FPS vs llvmpipe 4–16 FPS（快 25–100×）
稳定性      : gltri 连跑 10 次，10/10 全通过
真实应用    : neverball 星空/星云渲染完全正常（xwd 直抓验证）
```

### 能力上限

```
Max core profile version: 0.0        ← 没有 core profile
Max compat profile version: 2.1
Max GLES[23] profile version: 3.1
GLSL ES 3.10, 200 个扩展
```

**这个上限是 Mali 决定的**（专有驱动只给 GLES 3.1，没有桌面 GL core profile），
不是 virgl 的限制 —— virgl 会原样透传宿主能力。

### 可视桌面

- `Xorg + modesetting` 直驱 `/dev/dri/card0` → X 下 GL 也是 virgl
- `x11vnc` 提供 5901，QEMU 层 `hostfwd` 直连，无需 SSH 隧道
- 一键脚本：`scripts/start-gpu-vm.sh`

---

## 路线 ①（Vulkan + root）—— 2026-12-07 实测，未变

| 项目 | 证据 |
|---|---|
| **PanVK 在 xaga 上可用** | PanProbe `pass=41 fail=0 skip=0`；`kbase: CSF driver, uAPI 1.18` |
| **virglrenderer + Venus 编到 Android** | 99/99 目标，bionic/AArch64 |
| **venus 渲染链路端到端** | `vkCreateDevice→AllocateMemory→QueueSubmit→WaitForFences` 全返回 0 |
| **Mali 兼容层 6 特性** | 必须编 **glibc** 版给 guest 用 |
| **apiVersion 1.1 → 1.4** | `MESA_VK_VERSION_OVERRIDE=1.4`（根因是 `ANDROID_STRICT` 条件编译） |
| **KVM 可用** | `KVM_GET_API_VERSION=12`、`CREATE_VM`、`CREATE_VCPU` 全成功 |
| **vkcube** | `Selected GPU 0: Virtio-GPU Venus (Mali-G610 MC6)` |

**当前限制**：guest 侧 apiVersion 只报 1.1.177。要让 DXVK 可用需报 1.3 +
`VK_KHR_maintenance5`。

---

## ❌ 已知不可用

| 项目 | 原因 |
|---|---|
| **厂商 Mali + venus（无 root Vulkan）** | 驱动不能导出 dma-buf（三条子路径全断，见上） |
| DXVK 2.7+ | 缺 `VK_KHR_maintenance5`，兼容层不模拟 |
| DXVK 3.x | 还要 `maintenance6` + `load_store_op_none` + `transform_feedback` |
| 零拷贝 AHB 呈现 | Android EGL 缺 `EGL_EXT_image_dma_buf_import` |
| vmvga + KVM | VMware 无 ARM64 版 SVGA3D 驱动 |
| GL 3.3+/4.x（无 root） | Mali 专有驱动只到 GLES 3.1 |

---

## 自己踩出来、上游文档里没有的坑

1. **兼容层必须编 glibc 版给 guest**（bionic 版依赖 `libdl.so`，guest 只有 `libdl.so.2`，加载器**静默跳过**，必须 `VK_LOADER_DEBUG=layer,error` 才看得到）

2. **apiVersion 1.1 的真实成因**：`vn_instance.h` 的 `VN_MAX_API_VERSION` 按 `ANDROID_STRICT` 分支，Ubuntu 官方包走最低那支

3. **QEMU 链接 virglrenderer 要补三个符号**：`timespec_get`、`property_get`、`AHardwareBuffer_*`

4. **venus 必须关 fence feedback**：`VN_PERF=no_fence_feedback`，不设不是慢，是**永久卡住**

5. **【新】virglrenderer 的 `have_egl` 绑死了 gbm**：Android 有 EGL 没 gbm → vrend 的 EGL 路径编不进来，报错只有一句 `EGL is not supported on this platform`

6. **【新】AHB 分配器有三个隐藏 bug**：`width=size` 配 RGBA8888 会让 buffer 变成 4 倍；`GPU_DATA_BUFFER` 与 `GPU_COLOR_OUTPUT` 并存会被 gralloc 拒绝；数据缓冲必须用 `AHARDWAREBUFFER_FORMAT_BLOB`

7. **【新】验证渲染结果要用 guest 内部的 `xwd`，不要相信 VNC 截图**：x11vnc 的增量更新会留旧内容，我因此误判过一次「渲染有 bug」

---

## 与已有工作的关系

| 项目 | 他们做了什么 | 我们用了什么 |
|---|---|---|
| [Bruh938/QEMUCompanion](https://github.com/Bruh938/QEMUCompanion) | QEMU 编到 Android 的全套脏活 | `build-qemu.sh` 作为基础 |
| [DroidHost](https://github.com/linuszz/DroidHost) | Mali + Venus 全链路 + 14 条失败史 | Mali 兼容层源码 |
| [Haven](https://glasshaven.github.io/Haven/gpu-acceleration.html) | R1–R8 逐层根因分析 | AHB 分配器思路 |
| [zenithblue-oss/panvk-kbase-android](https://github.com/zenithblue-oss/panvk-kbase-android) | PanVK on kbase（v6–v14） | 直接使用其 release |

**我们独有的部分**：把「Android 原生 QEMU + KVM + GPU 加速」拼成一条链，
并且**同时给出了 root 与无 root 两条可用路径**。

边界要说清：
- 不是「首个 Mali + Venus」（DroidHost / Haven 都做过）
- 不是「首个 Android 上跑 QEMU」（QEMUCompanion / Limbo / Vectras 都做过）
- 不是「首个手机跑 KVM」（很多人做过）
- **是**「把这三者拼在一起」+「打通了无 root 的 GL 路径」

---

## 目录

```
gpu/
├── STATUS.md                       本文件（总状态）
├── README.md                       路线总览
├── FINDING-virgl-vrend-works.md    ★ 路线② 完整记录（新）
├── FINDING-venus-proxy-fd.md       ★ 路线③ 为何堵死（完整因果链）
├── FINDING-venus-*.md              路线①/③ 的过程记录
├── FINDING-kvm-*.md                KVM 相关
├── patches/                        38 个可重放补丁
├── scripts/
│   ├── start-gpu-vm.sh             ★ 路线② 一键启动（新）
│   ├── boot-virgl-kvm.sh           ★ 路线② 启动脚本（新）
│   ├── boot-venus-kvm.sh           路线①/③ 启动脚本
│   └── vncsnap.py                  零依赖 VNC 截图工具
└── releases/                       二进制与截图
```
