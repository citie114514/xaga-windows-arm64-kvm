# GPU 加速进度（诚实版）

> 最后更新：**2026-12-12 晚**（上一版 2026-12-12 下午）
>
> **本文严格区分「已实测」与「待验证」。** 写代码很容易，把没验证的说成验证过才是害人。

---

## 🔴 2026-12-13 00:30 最新：Windows 11 ARM64 在 xaga KVM 上**起不来**

真机跑了 4 种组合（virtio-gpu/ramfb × cpu host/max），全部失败：

- UEFI 能起来、能识别 ISO（`FS1: USB(0x2,0x0)/VenMedia(…CD00)` UDF 分区）
- `\efi\boot\bootaa64.efi` 存在（2,622,784 B，`dir` 实测）
- 但 Windows bootmgr **卡死**：qemu CPU 103% 空转，`read_bytes` 停在 68,513,792 B 不再增长
- qemu stderr 空、serial 空、dmesg 无 KVM 报错

**障碍顺序要更正**：原以为「能启动 → GPU 不行」，实际是
「UEFI 能启动 → bootmgr 卡死 → 连 GPU 都轮不到」。

详见 [`FINDING-2026-12-12-win11arm64-kvm-boot-hang.md`](FINDING-2026-12-12-win11arm64-kvm-boot-hang.md)。

---

## ✅ 2026-12-12 晚 重大更正：Windows 侧 GPU 通路找到了

**之前判断「Windows guest 没有 virtio-gpu 驱动，GPU 加速无从谈起」—— 这个判断是错的。**

[`utmapp/viogpu-wddm`](https://github.com/utmapp/viogpu-wddm) **v0.6（2026-11-17）**
提供**已签名**的 ARM64X 驱动包，`viogpu3d` 的 INF 直接注册：

- **Neptune UMD**（`neptune_umd.dll`）= Mesa 的 Direct3D over virtio
- **Venus Vulkan ICD**（`virtio_icd.json` → `vulkan_virtio.dll`）

release note 原话：**「Vulkan (Venus) works out of the box」**，且 Vulkan 驱动已包成
**ARM64X**，x64 模拟的 Vulkan 应用（含多数 Steam 游戏）也能用 Venus。

**Windows 侧完整链路：**

```
D3D9/10/11 应用
  → DXVK（旁置 d3d9.dll / d3d11.dll）
  → vulkan_virtio.dll（Venus ICD）
  → virtio-gpu（QEMU venus=on）
  → 宿主 Mali-G610 Vulkan
```

不需要自建 VS2022 + WDK，直接用官方签名包。
完整方案见 [`WINDOWS-ARM64-PLAN.md`](WINDOWS-ARM64-PLAN.md)。

### 镜像素材已备齐并校验

| 项 | 值 |
|---|---|
| 版本 | Windows 11 24H2 **build 26100.10251 arm64** Professional en-us |
| UUP 文件 | **67 个，8.3 GB** |
| 校验 | **sha1 全通过：ok=67 / bad=0 / miss=0** |
| 驱动 | `viogpu3d-arm64x-signed.zip`（2.78 MB）+ `viogpudo-arm64-signed.zip` |

### 当前两个硬阻断

| # | 阻断 | 现状 |
|---|---|---|
| A | **本机磁盘不足** | C: 2.13 GB / D: 9.88 GB；构建需约 **23 GB** 临时空间 |
| B | **xaga 手机离线** | `192.168.31.26` ARP 无条目、全 65535 端口 0 监听 |

---

## ⚠️ 2026-12-12 下午 更正（请先读这段）

**「宿主自己从 `/dev/dma_heap/*` 分配再导入」不能解决 KVM 下的 venus 问题。**
2026-12-11 那版把它当成出路，**实测走不通**：那条路解决的是「vrend 需要一块可用的
宿主显存」，而 venus 的数据 blob 需要的是「宿主 Vulkan 驱动 export 出一个可被 guest
引用的对象」。Mali 厂商驱动 `exportable=0`，这一步**在驱动层面就不存在**。

2026-12-12 当天把四条路线全部走到终点，得到唯一硬结论：

```
vkr: ext mem dma_buf: features=0x4 exportFromImported=0x0 compatible=0x200 exportable=0
vkr: failed to look up object 7 of type 8
vkr: vkBindBufferMemory2 resulted in CS error
```

**KVM + venus 在 Mali-G610 上的唯一障碍是宿主驱动缺 `EXPORTABLE` 能力。**
与 guest 内核、KVM memslot、`blob_mem` 取值、`ram_device_ptr` 全部无关。
完整证据链见 [`FINDING-2026-12-12-kvm-blob-efault.md`](FINDING-2026-12-12-kvm-blob-efault.md)。

同时当天也拿到两个**真实进展**（不是推论，是实测数字）：

| 进展 | 证据 |
|---|---|
| KVM 下 `kvm run failed Bad address` **彻底消除** | 计数 = 0（此前每次必崩） |
| Vulkan buffer 首次做到 分配+映射+写入+回读 全通 | `buf 4096 B : alloc 0.1 ms map 3.0 ms`、`R ok: v[0]=0 v[last]=255` |

---

## 一句话现状

**三条路线，两条已通，第三条卡在宿主驱动能力上：**
- **Vulkan + root**（PanVK）→ ✅ vkcube 跑过
- **OpenGL + 无 root**（厂商 Mali + vrend）→ ✅ **2026-12-10 打通**，有桌面、有跑分、有截图
- **Vulkan + 无 root**（厂商 Mali + venus）→ 🔴 **2026-12-12 定位到唯一根因**：
  宿主 Mali `exportable=0`，venus 数据 blob 无法建立。枚举通、单 buffer 通，
  多 buffer / 真实渲染在 `vkBindBufferMemory2` 断（详见
  [`FINDING-2026-12-12-kvm-blob-efault.md`](FINDING-2026-12-12-kvm-blob-efault.md)）

---

## 三条路线对照（核心表）

| | **① Vulkan + root** | **② OpenGL + 无 root** | **③ Vulkan + 无 root** |
|---|---|---|---|
| 宿主 GPU 驱动 | PanVK（Mesa 开源，需 `/dev/mali0`） | 厂商 Mali（`libGLES_mali.so`） | 厂商 Mali |
| 需要 root | **是** | **否** | **否**（实测确认） |
| 渲染后端 | venus → PanVK | vrend → EGL → Mali GLES | venus → Mali |
| guest API | Vulkan 1.1.177 | **GL 2.1 / GLES 3.1** | Vulkan 1.4.307（枚举已通） |
| 状态 | ✅ **已通**（2026-12-07） | ✅ **已通**（2026-12-10） | 🟡 **分配已通 / 映射待修**（2026-12-11） |
| 证据 | `vkcube: Selected GPU 0: Virtio-GPU Venus (Mali-G610 MC6)` | glmark2 **412 分**、A/B 快 25–100×、neverball 渲染正常 | `vkAllocateMemory` 成功；`vkMapMemory` 仍失败 |
| 能跑 | Vulkan 应用 | GL/GLES 应用、老游戏、wined3d D3D9 | — |
| DXVK | 受限于 apiVersion 1.1 | 不适用 | 待映射修好后可评估 |

**关于 ③ 的正确认识（2026-12-11 更正）**：
厂商 Mali 驱动确实**只能 import dma-buf，不能 export**（`features=0x4`）。
但正确的解法不是「想办法让它导出」，而是**宿主自己从 `/dev/dma_heap/*` 分配 dma-buf，再导入给它**
—— 这正是 DroidDeck / MaliBridge 在 Mali 上跑 DXVK 的做法。

实测（`gpu/releases/dmabuf_import_test.c`，**普通 shell 用户，无 root**）：

```
device: Mali-G610 MC6  api=1.4.363
features: geometryShader=1 fillModeNonSolid=1 multiViewport=1
          shaderClipDistance=1 shaderCullDistance=1
          robustBufferAccess=1 dualSrcBlend=1 textureCompressionBC=1
heap system / system-uncached / mtk_mm / mtk_mm-uncached
  → import VK_SUCCESS + map VK_SUCCESS（四个全部）
```

顺带更正另一处旧读数：早先记录的「厂商 Mali api 1.1.177 / `features=0x4`」是**探针 bug**
（`VkPhysicalDeviceProperties` 只声明了 6 个字段，驱动写越界）。真值是 **Vulkan 1.4.363，DXVK 要的 9 项特性全齐**。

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

## 路线 ③ 进展（2026-12-11）

完整记录见 [`FINDING-venus-mali-import-fix.md`](FINDING-venus-mali-import-fix.md)。要点：

| 项 | 结果 |
|---|---|
| dma_buf 导入可行性（无 root） | ✅ 四个 heap 全通（`system` / `system-uncached` / `mtk_mm` / `mtk_mm-uncached`） |
| 宿主渲染器重编（无 WSL，Windows NDK） | ✅ `libvirglrenderer.so` / `virgl_render_server` / `virgl_test_server` 全部产出 |
| dma-heap 分配补丁 | ✅ 写入 `vkr_device_memory.c`，见 [`virgl-venus-android/`](virgl-venus-android/) |
| guest venus 枚举 | ✅ `Virtio-GPU Venus (Mali-G610 MC6)` / api 1.4.307 / `DRIVER_ID_MESA_VENUS` |
| **`vkAllocateMemory`** | ✅ **成功**（三种内存类型全部通过 —— 这就是此前一直失败的那一步） |
| `vkMapMemory` | 🟡 映射建立成功，但只有**第一页**有 backing（边界精确在 4096 字节） |
| guest 稳定性 | ❌ 写 4096 及以后会打死 guest（`kvm run failed Bad address`） |
| **根因** | ✅ **已定位**：宿主内核 `CONFIG_UDMABUF` 未开 |
| `vkmark` 分数 | ❌ 未取得（等内核换好） |

venus 命令流对比（QEMU 侧统计）：

| 命令 | 旧渲染器 | 新渲染器 |
|---|---|---|
| `RESOURCE_CREATE_BLOB` (0x10a) | 0 | 1 |
| `CTX_CREATE` (0x203) | 0 | 1 |
| `RESOURCE_MAP_BLOB` (0x10c) | 0 | 4 |
| `SUBMIT_3D` (0x207) | 0 | 6 |

**下一步（已明确）**：换内核打开 `CONFIG_UDMABUF`。

证据链完整：
- 宿主侧实测 `blob_size 1048576 / real_fd_size 1048576 / fd_type 0 (DMABUF)` —— 完全正确
- guest 侧 `0x10c`(CREATE_BLOB) ×3、`0x208`(MAP_BLOB) ×3、`0x207`(SUBMIT_3D) ×6 —— 完全正常
- 逐点单字节写：offset 0/1/4095 成功，4096 崩 —— **只有一页有 backing**
- QEMU 用 `memory_region_init_ram_ptr()` 把 blob 当 guest RAM，普通 dma-buf 进不了 KVM 二级页表
- 内核 `# CONFIG_UDMABUF is not set`，`/dev/udmabuf` 不存在
- 依赖全满足：`CONFIG_DMA_SHARED_BUFFER=y`、`CONFIG_MEMFD_CREATE=y`、`CONFIG_EXPERT=y`

完整记录与实施方案见 [`FINDING-venus-needs-udmabuf.md`](FINDING-venus-needs-udmabuf.md)。

另外已证伪一条路：**vtest 走 TCP 中继不可行**（`MESA-VIRTIO: invalid cmsghdr`）——
vtest 用 `SCM_RIGHTS` 传 fd，跨 VM 边界传不了文件描述符。跨 VM 只能走 virtio-gpu blob。

---

## 目录

```
gpu/
├── STATUS.md                       本文件（总状态）
├── README.md                       路线总览
├── FINDING-virgl-vrend-works.md    ★ 路线② 完整记录
├── FINDING-venus-needs-udmabuf.md   ★★★ 路线③ 最终定位：缺 CONFIG_UDMABUF（2026-12-11）
├── FINDING-venus-mali-import-fix.md 路线③ dma_buf 导入式分配（已被上面那份取代）
├── FINDING-venus-proxy-fd.md       路线③ 早期因果链（部分结论已被上面更正）
├── FINDING-venus-*.md              路线①/③ 的过程记录
├── FINDING-kvm-*.md                KVM 相关
├── virgl-venus-android/            ★ venus-only virglrenderer 的源码改动与构建说明（新）
├── patches/                        39 个可重放补丁
├── scripts/
│   ├── build-virgl-venus-android-win.sh ★ Windows NDK 构建 venus 渲染器（新）
│   ├── start-gpu-vm.sh             路线② 一键启动
│   ├── boot-virgl-kvm.sh           路线② 启动脚本
│   ├── boot-venus-fix.sh           ★ 路线③ dma_heap 修复版启动（新）
│   ├── boot-venus-kvm.sh           路线①/③ 旧启动脚本
│   └── vncsnap.py                  零依赖 VNC 截图工具
└── releases/
    ├── dmabuf_import_test.c        ★ Mali dma_buf 导入验证程序（新）
    ├── venus_memtest.c             ★ venus 内存分配/提交测试（新）
    ├── vtcpbridge.c / vtcp2unix.py ★ vtest over TCP 中继（已证伪，留作记录）
    └── ...                         其余二进制与截图
```
