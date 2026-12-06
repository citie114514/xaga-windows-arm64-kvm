# 路线 A：TCG x86_64 + vmvga（QEMU 宿主侧 DXVK）

> **状态**：G1 闸门已通过（PanVK 在 xaga 上 41/41）。QEMU 与 DXVK 的 bionic 重编尚未开始。
> **适用 guest**：Windows 7 / Vista / XP（x86）。**不支持 ARM64 Windows**。

---

## 1. 这条路线解决什么问题

Mali 厂商驱动有一个硬缺陷：**只能 import dma-buf，不能 export**（DroidHost 实测 `dma_buf features 0x4`）。这让 Venus 路线必须绕道，但也意味着——

**vmvga 路线的 DXVK 与 Vulkan 在同一个宿主进程里，根本不需要导出 dma-buf。**

这是 Mali 上唯一不需要导出能力的 3D 方案。代价是它只能配 x86 guest（VMware 没有 ARM64 版 SVGA3D 驱动，Broadcom 官方文档明确 Fusion on Apple silicon 不支持 Win11 ARM 的 3D 加速）。

---

## 2. 链路

```
x86 Windows guest (Win7 / Vista)
   ↓ D3D9 / D3D11 调用
VMware SVGA3D FIFO（QEMU 设备）
   ↓ QEMU 进程内（bionic）
DXVK（bionic，dlopen）
   ↓
Vulkan loader → PanVK（bionic，/dev/mali0）
   ↓
Mali-G610
```

**全程不经过 TCG 翻译器**——TCG 只负责跑 x86 CPU 指令。图形计算完全在宿主 GPU 上，所以「图形快了」和「TCG 优化」是两件无关的事。

---

## 3. G1 闸门：PanVK 在 xaga 上能不能跑

### 实测结果（2026-12-06，xagapro / Android 15 / kernel 5.10.247）

驱动：`panvk-kbase-v26.3.1`（`libvulkan_panfrost-android-aarch64.so`，sha256 `62c2b3f9…`）
探针：PanProbe 1.3.2（`PanProbe-v1.3.2.apk`，sha256 `104801b5…`）

```
I MESA: kbase: CSF driver, uAPI version 1.18, page_size=4096
I MESA: kbase: coherency mode 31 (none), shaderDeviceClock off
I MESA: kbase: GPU not IO-coherent: HOST_COHERENT dma-heap BOs from /dev/dma_heap/system-uncached
I MESA: panvk: gpu_id 0xa8670000 variant 0 arch v10 model Mali-G610 texture_features 0xc1fe039e
I MESA: panvk: BC emulation on, lowmem (native compressed mask 0xc1fe039e)
W MESA: kbase: KBASE_IOCTL_MEM_ALLOC_EX failed: Inappropriate ioctl; trying KBASE_IOCTL_MEM_ALLOC
I MESA: kbase: mem_alloc via ALLOC
I MESA: kbase: queue_group_create layout=32 bytes, 1 CS, csi_handlers 0x0
I MESA: kbase: tiler_heap_init layout=16 bytes
I MESA: panvk: device TLS 2048 B/thread x 2048 threads x 21 core IDs = 84 MiB VA, 24 MiB backed
I PanProbe: PANPROBE_RESULT driver=Mesa 26.3.0-devel (git-795ca7ff3e, p0175, 2026-10-31) pass=41 fail=0 skip=0
```

### 判据逐条对照

| 判据 | 预期（计划中的失败判据） | 实测 | 结果 |
|---|---|---|---|
| CSF 驱动 | 必须走 CSF，不能 fallback | `CSF driver, uAPI version 1.18` | ✅ |
| `queue_group_create` layout | 32 = 正常；40/112 = fallback | `layout=32 bytes` | ✅ |
| `tiler_heap_init` layout | 16 = 正常 | `layout=16 bytes` | ✅ |
| GPU 识别 | arch v10 / Mali-G610 | `arch v10 model Mali-G610` | ✅ |
| `mem_alloc` 路径 | `ALLOC_EX` 优先，`ALLOC` 兜底 | `ALLOC_EX failed → via ALLOC` | ⚠️ 走兜底但成功 |
| 测试通过率 | 41/41 | `pass=41 fail=0 skip=0` | ✅ |

**结论：G1 通过。PanVK 在 xaga（MT6895 / Mali-G610 v10）上完全可用。**

补充：`panvk-kbase-android` 的 README 把 G610 标为 "Untested here"，本次实测把它从未测变成已验证，可以回报上游。

### 已知的两个非致命现象

1. **`KBASE_IOCTL_MEM_ALLOC_EX failed`** — 内核 `5.10.247-android12-9-Pandora` 的 kbase 不支持 `ALLOC_EX`，退回 `ALLOC`。功能正常，但 `ALLOC_EX` 提供的一些能力（如按需清零优化）拿不到。
2. **`coherency mode 31 (none)`** — GPU 非 IO 一致，所以 PanVK 从 `/dev/dma_heap/system-uncached` 取 HOST_COHERENT BO。这与路线 B 的 vtest coherency 问题是同一根源，见 `docs/10`。

---

## 4. 接下来要做的三件事

### 4.1 QEMU 编 bionic + 叠加 vmvga 设备

- 基线 QEMU 11.1.x（与 AtlasVM 的 11.1.93 对齐，便于对照日志）
- 设备代码：`qemus/qemu-vmvga` 的 6 个文件
  - `hw/display/vmware_vga.c`
  - `hw/display/vmware_vga_3d.c`
  - `hw/display/vmware_vga_dxvk.c`
  - `hw/display/vmware_vga_dxvk_wsi.c`
  - `hw/display/vmware_vga_vgpu10.c`
  - `hw/acpi/host-battery.c`（可选，给 guest 报电量）
- `--target-list=x86_64-softmmu,i386-softmmu`
- NDK 工具链，链接 bionic libc

### 4.2 DXVK 编 bionic

- **先 2.7，不要先 3.1.1**：DXVK 2.7 要 Vulkan 1.3 + `VK_KHR_maintenance5`；3.x 要 Vulkan 1.4，兼容面窄
- 输出 `libdxvk_d3d8/d3d9/d3d10core/d3d11/dxgi.so`
- QEMU 侧是 `dlopen` 加载，换版本通常不用重编 QEMU

### 4.3 Mali 兼容层

DXVK 在 Mali 上会因缺特性被拒。需要模拟的 6 项（DroidHost 已逐个实现，可直接移植）：

| 特性 | 处理方式 |
|---|---|
| `fillModeNonSolid` | LINE / POINT 多边形按 FILL 画 |
| `multiViewport` | 报 maxViewports=16，实际只保留第一个 |
| `robustBufferAccess2` | 降级为 `robustBufferAccess` v1 |
| `shaderClipDistance` | 逐管线模拟（写 varying → 片元着色器 `OpKill`） |
| `shaderCullDistance` | 直接丢弃 |
| `dualSrcBlend` | SRC1 混合因子映射到 source alpha |
| `textureCompressionBC` | **先关**——CPU 解码让加载极慢，先求能跑 |

---

## 5. 启动参数

```bash
-accel tcg,thread=multi,split-wx=off
-smp 4
-m 2048
-vga vmware-svga,vgamem_mb=128,dxvk=on
-machine pc-q35-11.2
-device virtio-net-pci
-display vnc=:0
```

### 与 AtlasVM 的差异（重要）

| 项 | AtlasVM | 本项目 | 原因 |
|---|---|---|---|
| `-vga` 身份 | `nvidia-gtx-1060` | **`vmware-svga`** | NVIDIA 身份会让 guest 去装 NVIDIA 驱动然后发现不是真卡 |
| libc | glibc | **bionic** | Mali 没有 glibc 版驱动 |
| ICD | Turnip（Adreno） | **PanVK（Mali）** | Turnip 只认 Adreno |
| DXVK | 3.1.1 | **先 2.7** | 3.x 要 Vulkan 1.4 |

AtlasVM 的 QEMU 是 glibc 版，带的是 glibc 版 `libvulkan_freedreno.so`——**这条路在 xaga 上抄不过来**，因为 Mali 只有 bionic 驱动。

---

## 6. guest 侧

| Windows | VMware SVGA 驱动 | VMware Tools |
|---|---|---|
| Win7 / 8 / Server 2008-2012 | 8.17.03 | 11.3.5 |
| Vista / Server 2008 | 8.16.01 | 10.3.10 |
| XP / Server 2003 | 12.01.08 | 10.0.12 |

**不要用 Win10/11 x86**：TCG 翻译下 CPU 侧慢到不可用，GPU 加速救不了。

---

## 7. 失败模式与对策

| 现象 | 原因 | 对策 |
|---|---|---|
| `VMVGA: warning: 3D acceleration was requested, but DXVK initialization failed` | DXVK 拒绝了 Vulkan 设备 | 看紧跟的 `retrying DXVK initialization with diagnostics enabled` 输出；降 DXVK 版本 |
| `DXVK requires a Vulkan 1.3 capable loader` | loader 版本太老 | 换更新的 `libvulkan.so` |
| `no Vulkan device satisfies DXVK D3D9 requirements` | 缺 `maintenance5` / `robustness2` | 降 DXVK 到 2.0 或 1.10 |
| dlopen 失败 | libc 不匹配 | 用 `gpu/scripts/verify-icd.sh` 判定 |
| guest 装 NVIDIA 驱动后花屏 | `-vga` 身份错 | 改成 `vmware-svga` |
| 黑屏但有 VNC | DXVK 初始化失败后回退 2D | 查 QEMU 日志的 `VMVGA-D3D9-DXVK` 行 |
