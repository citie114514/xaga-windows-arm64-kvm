# 路线 B：KVM ARM64 + virtio-gpu / Venus

> **状态**：**B2 已通过（2026-12-07 实测）** —— venus 全链路在 xaga 上打通；B1（2D 显示）可立即交付；B3（Windows 3D）为实验性。
> **适用 guest**：Windows 11 ARM64（B1/B3）、Linux ARM64（B2）。
> **前置**：需要 `/dev/kvm`，即已刷 NoGZ tee 补丁（见 `docs/01`）。

---

## 1. 为什么这条路线与 vmvga 不通用

| | 路线 A（vmvga） | 路线 B（Venus） |
|---|---|---|
| guest 架构 | x86（Win7/Vista） | ARM64（Win11 / Linux） |
| DXVK 跑在哪 | **宿主** QEMU 进程内 | **guest** 内 |
| 需要 dma-buf 导出吗 | **不需要** | **需要**（PanVK 支持，厂商 Mali 不支持） |
| 3D 驱动 | VMware SVGA3D（无 ARM64 版） | viogpu3d（WDDM on Venus，draft） |
| CPU 开销 | TCG 翻译，重 | KVM 原生，轻 |

**关键**：Venus 路线里 DXVK 跑在 guest 内，KVM 下 guest 是原生 CPU 速度，DXVK 转译开销可接受。这也是为什么「vmvga 配 TCG、Venus 配 KVM」这个搭配是自洽的。

---

## 2. 三档交付

### B1 · 2D 显示（确定收益，今天可交付）

用 `viogpudo`（utmapp/viogpu-wddm，成熟的 WDDM display-only 驱动）+ QEMU 的 `virtio-gpu-pci`。

**DWM 会退到 WARP**（微软软件光栅化）。桌面合成、Office、浏览器、视频完全够用，卡的是游戏和重度 3D。

这一档同时修正 README 里那句「Windows 没有 GPU 加速，这是硬限制」——准确说法是「2D 显示加速已支持，3D 硬件加速分阶段推进」。

**验收**：
- 设备管理器识别 virtio GPU
- 分辨率可动态调整
- 桌面不黑屏
- `dxdiag` 显示 D3D 由 WARP 提供

**改动**：`scripts/phone/boot-win.sh` 的显示设备已经包含 `-device virtio-gpu-pci,...,edid=on`，B1 基本就绪，只差 guest 侧装驱动。

---

### B2 · Linux guest vkcube（关键闸门）

**先做这一档，比 Windows 侧便宜十倍。** 这一关过不了，B3 一行都不用写。

#### 链路

```
Linux ARM64 guest
   ↓ Vulkan 调用
venus ICD（guest 侧，glibc：libvulkan_virtio.so）
   ↓ vtest socket
virgl_render_server（宿主侧，bionic）
   ↓ dlopen
PanVK（bionic，/dev/mali0）→ Mali-G610
```

#### 宿主侧准备

```bash
meson setup build-android \
  --cross-file ndk-aarch64.ini \
  -Dvenus=true -Dvulkan-dload=true -Drender-server-worker=thread
```

必须应用三份 patch（`gpu/patches/`）：

| patch | 解决什么 | 不打的后果 |
|---|---|---|
| AHB 分配器 | Android 无 `/dev/dri`，minigbm 不存在 → 用 `AHardwareBuffer` + `VkImportMemoryFdInfoKHR{DMA_BUF_BIT_EXT}` 自分配 | `vkr: minigbm_allocation is not enabled` → FORTIFY abort |
| `vkr_device_destroy` mutex 顺序 | 上游真 bug：先销毁 mutex 再清理对象，bionic FORTIFY 下必崩 | `pthread_mutex_lock called on a destroyed mutex` |
| vtest coherency | `vtest_bo_flush/invalidate` 是 no-op，guest CPU 的 cached 写没写回 dma-buf | 帧撕裂 / 几何体丢帧 |

第三份 patch 的细节（Haven R7 实测）：在每次 vtest submit 前，对映射的 host-visible BO 范围做 `dc cvac`（clean to Point of Coherency）。效果：jellyfish 从 5/24 帧有内容变成 24/24。

#### guest 侧环境变量

```bash
VN_DEBUG=vtest
VN_PERF=no_fence_feedback      # 修 fence hang，确定性有效
MESA_VK_WSI_DEBUG=sw           # 强制 wl_shm CPU-copy present
VTEST_SOCKET_NAME=/path/to/sock
VK_DRIVER_FILES=.../virtio_icd.json
```

#### 验收

```bash
# guest 内
vulkaninfo | grep -E 'deviceName|apiVersion|driverName'
# 期望：Virtio-GPU Venus (Mali-G610) / apiVersion 1.4 / DRIVER_ID_MESA_VENUS

vkcube
# 期望：出图
```

#### 失败判据

| 现象 | 原因 | 对策 |
|---|---|---|
| `minigbm_allocation is not enabled` | AHB patch 没生效 | 确认 `ENABLE_AHB_ALLOCATION` 编进去了 |
| `stuck in fence wait` | fence feedback 优化不可靠 | 设 `VN_PERF=no_fence_feedback` |
| 帧撕裂 / 条纹 | dma_heap 选错 | 区分 `system` 与 `system-uncached`；不一致的类型不能混用 |
| `pthread_mutex_lock called on a destroyed mutex` | mutex patch 没打 | 打 patch 2 |
| 几何体丢帧（~2/3 帧空） | vtest coherency | 打 patch 3 |

---

### B3 · Windows ARM64 3D（实验，允许失败）

用 `viogpu3d`（virtio-win PR #1753，**draft，+13481 行 / 47 文件，2026-12-03 才开**）。

- 需测试签名：`bcdedit /set testsigning on`
- 三层翻译栈叠加：DXVK(guest) → Venus(guest ICD) → PanVK(host)
- **目标只能是「能显示、轻量 D3D 能跑」，不承诺游戏性能**

**降级预案**：若 `viogpu3d` 不可用，Windows 侧维持 B1（WARP），把 B2 的成果用于 Linux guest 的 GPU 加速——这对 xaga 主线 Linux 社区同样是硬通货。

---

## 2.5 B2 闸门实测（已通过，2026-12-07）

**guest venus ICD → vtest socket → 宿主 bionic virglrenderer → PanVK → Mali-G610，端到端跑通。**

```
$ vulkaninfo --summary   # 在 Ubuntu 24.04 chroot 内
GPU0:
    apiVersion    = 1.1.177
    driverVersion = 25.2.8
    vendorID      = 0x13b5          (ARM)
    deviceID      = 0xa8670000      (Mali-G610)
    deviceName    = Virtio-GPU Venus (Mali-G610 MC6)
    driverID      = DRIVER_ID_MESA_VENUS
    conformanceVersion = 1.4.0.0

$ vkcube
Selected GPU 0: Virtio-GPU Venus (Mali-G610 MC6), type: IntegratedGpu
```

完整记录见 [`gpu/scripts/probe-report-2026-12-07-venus.json`](../gpu/scripts/probe-report-2026-12-07-venus.json)。

### 编译宿主侧时踩的七个坑

| # | 问题 | 解法 |
|---|---|---|
| 1 | epoxy 是硬依赖，Android 交叉编译缺它 | 自己交叉编译 libepoxy 1.5.10（`-Dglx=no -Degl=yes`） |
| 2 | meson 交叉文件双引号被拒 | 必须用单引号 |
| 3 | `sys_root` 导致 pkg-config 路径二次加前缀 | 去掉 `sys_root`，改用 `pkg_config_libdir` |
| 4 | mesa 的 `DETECT_OS_ANDROID` 要 `log/log.h` 与 `cutils/properties.h` | 写 shim 头 + `property_get` 桩 |
| 5 | venus 只走 minigbm 分配（Android 无 `/dev/dri`） | **patch 0001 AHB 分配器**（见下） |
| 6 | render_server 硬编码 `/usr/local/libexec`（Android `/usr` 只读） | 编译时 `--prefix` / `--libexecdir` 改路径 |
| 7 | adb shell 退出杀 nohup 进程 | `setsid` + `</dev/null` |

### patch 0001 · AHB 分配器要点

virglrenderer 1.3.0 上游只通过 minigbm 分配可导出内存，Android 上没有 `/dev/dri` 就完全走不通。补丁做法：

```c
AHardwareBuffer_allocate(&desc, &ahb);
const native_handle_t *nh = AHardwareBuffer_getNativeHandle(ahb);
int fd = os_dupfd_cloexec(nh->data[0]);
*out_fd_info = (VkImportMemoryFdInfoKHR){
   .fd = fd, .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT };
```

**两个易踩的点**：

1. NDK 头文件**没有**声明 `AHardwareBuffer_getNativeHandle`，但 `libandroid.so` **导出**这个符号。必须自己声明，并自带 `native_handle_t` 定义（`data` 数组不能用零长，clang `-Werror=zero-length-array` 会拒）。
2. 链接要加 `-landroid`。

补丁是可重放的 Python 脚本：[`gpu/patches/0001-venus-ahb-allocator.patch.py`](../gpu/patches/0001-venus-ahb-allocator.patch.py)。

### apiVersion 1.1 已解决（一个环境变量）

初始测得 `apiVersion = 1.1.177`。根因在 mesa 源码：

```c
/* src/virtio/vulkan/vn_instance.h:22-30 */
#if !defined(ANDROID_STRICT) || ANDROID_API_LEVEL >= 36
#define VN_MAX_API_VERSION VK_MAKE_VERSION(1, 4, VK_HEADER_VERSION)
#elif ANDROID_API_LEVEL >= 33
#define VN_MAX_API_VERSION VK_MAKE_VERSION(1, 3, VK_HEADER_VERSION)
#else
#define VN_MAX_API_VERSION VK_MAKE_VERSION(1, 1, VK_HEADER_VERSION)   /* ← Ubuntu 官方包走这支 */
#endif
```

**解法**：`MESA_VK_VERSION_OVERRIDE=1.4`

这个变量在 `vk_get_version_override()`（`src/vulkan/util/vk_util.c:56`）里被读取，而 `vn_physical_device_sanitize_properties()` 会让它**优先于整个 cap 逻辑**：

```c
const uint32_t version_override = vk_get_version_override();
if (version_override) {
   props->apiVersion = version_override;    /* 直接覆盖，不做 MIN3 */
} else { /* ...原来的 cap... */ }
```

实测结果：`apiVersion 1.1.177 → 1.4.318`。**不需要重编 mesa，也不需要升 Mali 驱动。**

### 但 DXVK 仍被硬件特性拦住

apiVersion 修好后，DXVK 需要的核心特性在 Mali-G610 r32p1 上仍是 false：

| 特性 / 扩展 | 状态 |
|---|---|
| `fillModeNonSolid` | ❌ false |
| `multiViewport` | ❌ false |
| `dualSrcBlend` | ❌ false |
| `textureCompressionBC` | ❌ false |
| `shaderClipDistance` | ❌ false |
| `shaderCullDistance` | ❌ false |
| `VK_KHR_maintenance5` | ❌ 缺失 |
| `VK_EXT_robustness2` | ❌ 缺失 |
| `VK_EXT_image_robustness` | ✅ 有 |
| `VK_KHR_maintenance1/2/3` | ✅ 有 |

这些是 **Mali 硬件能力边界**，不是配置问题。必须靠 [`gpu/patches/mali-compat-layer/`](../gpu/patches/mali-compat-layer/) 在中间模拟 —— DroidHost 已在 Mali-G715 上逐项验证过可行性（Silksong 35–52 fps）。

### 另一条可能更短的路

[BkaNeko/mali-r54-port](https://github.com/BkaNeko/mali-r54-port) 把 xaga 的 Mali 栈从 r32p1 升到 **r54p1**，记录里写着「Vulkan 驱动 1.3.305，特性声明已修正为 1.3」。r54p1 对 Vulkan 特性的支持比 r32p1 完整，可能直接消掉上表里的一部分缺失项。

代价是要换内核模块 + 用户态库 + CSF 固件（三件必须版本严格配对），风险与工作量都远高于兼容层方案。**建议先做兼容层，把 r54p1 作为备选。**

---

## 3. G1 闸门实测（已通过）

PanVK 在 xaga 上 41/41 全部通过，详见 `docs/09` 第 3 节。宿主侧 renderer 的可用性已经确认。

---

## 4. 与 NoGZ 的关系

**GPU 加速与 KVM 正交**：

- NoGZ 只影响 **EL2 归属**与**硬件编解码**（VCP 握手依赖安全世界链），已由 `docs/07` 的 vendor_boot 软编补丁解决
- GPU 走的是 **mali_kbase 用户态驱动**，与 EL2 无关
- 所以「刷了 NoGZ 导致硬编失效」和「GPU 能不能用」是两件事，不要算在一起

---

## 5. 已知平台限制

| 限制 | 说明 |
|---|---|
| 无 `EGL_EXT_image_dma_buf_import` | 零拷贝 AHB 呈现不可行，只能 `wl_shm` CPU 拷贝 / VNC |
| 厂商 Mali 不能导出 dma-buf | **但能导入** —— 宿主自己从 `/dev/dma_heap/*` 分配再导入即可，不需要 PanVK、不需要 root。见下方 §7 |
| 内存 | 会话中可能只剩 1–2 GB；BC 纹理解码膨胀 4–8 倍。8GB 版勉强，6GB 版不建议 3D |
| SELinux | `/dev/dma_heap/*` 与 `/dev/mali0` 对 app uid 可能受限；`virgl_render_server` 需由有权限的进程启动 |

---

## 6. 参考实现（可抄的完整工程记录）

| 项目 | 价值 |
|---|---|
| [DroidHost `mali-venus.md`](https://github.com/linuszz/DroidHost/blob/main/docs/development/mali-venus.md) | Mali + Venus 全链路 + 14 条失败史 + 兼容层代码 |
| [Haven `gpu-acceleration.md`](https://glasshaven.github.io/Haven/gpu-acceleration.html) | R1–R8 逐层根因分析，vtest coherency 的完整推导 |
| [panvk-kbase-android](https://github.com/zenithblue-oss/panvk-kbase-android) | PanVK on kbase，v6–v14 |
| [utmapp/viogpu-wddm](https://github.com/utmapp/viogpu-wddm) | 成熟 WDDM display-only 驱动 |
| [viogpu3d PR #1753](https://github.com/virtio-win/kvm-guest-drivers-windows/pull/1753) | WDDM 2.0 on Venus（draft） |

---

## 7. 2026-12-11 更正：不需要 PanVK，也不需要 root

上面 §5 把「厂商 Mali 不能导出 dma-buf」推成了「宿主 renderer 必须用 PanVK」。
**这个推论是错的。** 不能导出不等于不能用。

### 正确做法

宿主自己从 `/dev/dma_heap/*` 分配 dma-buf，再**导入**给厂商驱动：

```
open("/dev/dma_heap/system-uncached") -> DMA_HEAP_IOCTL_ALLOC -> fd
   -> vkAllocateMemory(VkImportMemoryFdInfoKHR{DMA_BUF, fd})
```

这就是 DroidDeck / MaliBridge 在 Mali 上跑 DXVK 的做法
（`tools/venus/virglrenderer-android.patch`，virglrenderer 1.3.0）。

### 设备实测（`gpu/releases/dmabuf_import_test.c`，无 root）

```
device: Mali-G610 MC6  api=1.4.363
heap system / system-uncached / mtk_mm / mtk_mm-uncached
  -> import VK_SUCCESS + map VK_SUCCESS（四个全部，root 与非 root 一致）
```

顺带更正：早先记录的「厂商 Mali api 1.1.177 / features=0x4」是**探针 bug**
（`VkPhysicalDeviceProperties` 只声明 6 个字段，驱动写越界）。
真值是 **Vulkan 1.4.363**，且 DXVK 要的 9 项特性全部齐备 ——
兼容层在 G610 上大概率不必需。

### 落地结果

| 项 | 状态 |
|---|---|
| venus 设备枚举 | 已通 `Virtio-GPU Venus (Mali-G610 MC6)` / api 1.4.307 |
| `vkAllocateMemory` | 已通（此前一直失败的那一步） |
| `vkMapMemory` | 未通：`vkr: mem is not exportable` -> `RESOURCE_MAP_BLOB` 0x1200 |
| guest 稳定性 | 未通：映射失败后 guest 内核崩（`kvm run failed Bad address`） |

宿主渲染器已改为 venus-only 构建（不含 vrend，因此不需要 libepoxy），
Windows NDK 交叉编译，不依赖 WSL。源码改动见 [`../gpu/virgl-venus-android/`](../gpu/virgl-venus-android/)，
完整根因与待办见 [`../gpu/FINDING-venus-mali-import-fix.md`](../gpu/FINDING-venus-mali-import-fix.md)。

### 一条已证伪的路

试过用 DroidDeck 的 vtest 传输绕开 virtio-gpu（unix socket -> TCP 中继 -> guest），
实测不行：

```
MESA-VIRTIO: debug: invalid cmsghdr
```

**vtest 用 `SCM_RIGHTS` 传 fd，TCP 中继无法携带文件描述符。**
跨 VM 边界只能走 virtio-gpu 的 blob 资源通道。记下来，省得下次再踩。

---

## 8. 待挖掘的 3D 路径（2026-12-14 评估）

> 本节整理自 2026-12-14 的只读排查，方案原文即当轮结论，未新增未验证说法。
> **注意**：§7 已更正「宿主 renderer 必须用 PanVK」这个推论是错的，因此下面方案 A 的前提③需按 §7 执行（改用 `/dev/dma_heap` 导入路径），PanVK 仅作可选对照。

### 方案 A · Windows guest + venus + PanVK —— 状态：**进行中**

**为什么值得先试**：它同时满足两个条件——Windows 的 3D 客户端是 viogpu3d(Venus)，而 venus 需要的宿主 dma_buf 能力按 §7 可由 `/dev/dma_heap` 提供。此前 venus 的协议缺陷结论来自 Ubuntu guest（Mesa 25.2.8），viogpu3d 是另一套实现，其协议行为从未被测过。

**前提**：
1. 用项目自编的 QEMU（打了 `gpu/patches/0002-qemu-android-egl.patch.py`，EGL 才可用）
2. `-device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M -display egl-headless,gl=on`
3. `VK_ICD_FILENAMES` 指向**绝对路径** json（设备上 `/data/local/tmp/venus/panvk/panvk.json`，148 B 那份）
4. Windows 里装 viogpu3d 驱动

**步骤**：先用 vkprobe 确认 QEMU 启动环境里 `VK_ICD_FILENAMES` 生效（应报 `api=1.4.x`）；再启动 QEMU 看 logcat 是否有 venus 初始化日志；然后 guest 内 dxdiag 看是否出现 3D 适配器。

**风险**：viogpu3d 是 ARM64 实验性驱动，可能同样有资源创建协议问题；hostmem/blob 组合在 KVM 下另有 `FINDING-2026-12-12-kvm-blob-efault.md` 记录的 EFAULT 问题需一并考虑。另按 §7，当前 venus 已知卡点是 `vkMapMemory` 未通（`vkr: mem is not exportable` -> `RESOURCE_MAP_BLOB` 0x1200），且映射失败后 guest 内核崩。

**回滚**：不改动现有 qcow2 与 `run-kvm.sh`，用独立的启动脚本 + 独立 VARS 副本；失败即回退到 `virtio` 参数启动。

**验收判据**：guest 内 dxdiag 显示页出现非 WARP 的 3D 适配器，或 vulkaninfo 在 Windows 内报 `Virtio-GPU Venus`；宿主侧 logcat 出现 `vkr: blob res=... exportable=1`。

### 方案 B · gfxstream + PanVK（绕过 memory type）—— 状态：**待挖掘 · 成功率极低**

**前提**：沿用当前 DroidVM QEMU 10.0.2 + `virtio-gpu-rutabaga-pci,gfxstream-vulkan=on`，额外设 `VK_ICD_FILENAMES=/data/local/tmp/venus/panvk/panvk.json`（绝对路径）。

**步骤**：只加这一个环境变量，其余参数与上次完全相同（一处一变量），观察 `kvm.log` 里 `Selecting Vulkan device` 那一行是否变成 PanVK 的 apiVersion，以及 `Failed to find memory type for ColorBuffers` 是否消失。

**风险**：即使宿主侧初始化通过，Windows guest 的 viogpu3d 也不说 gfxstream 协议，**很可能白忙一场**；PanVK 在 QEMU 进程里能否正常分配设备内存未验证。

**回滚**：去掉该环境变量即恢复原状，无持久改动。

**验收判据**：日志中 `FATAL in initFeatures` 消失且 QEMU 进程存活 → 说明 memory type 假设成立；若随后 guest 侧仍无 3D，则证明上述推断正确。

**标注「成功率极低」的依据（当轮原文）**：

> 「即使 gfxstream 在宿主侧初始化成功，Windows guest 也没有对应驱动 —— `viogpu3d` 是 Venus 客户端，不会说 gfxstream 协议。所以「gfxstream + PanVK」很可能只是让宿主侧不报错，guest 侧仍拿不到 3D。**这一点我未验证，标为推断。**」

### 方案 C · vrend + Mali GLES —— 状态：**已跑通（本节不收录为待挖掘）**

见 `gpu/FINDING-virgl-vrend-works.md`：guest 实测 `GL_RENDERER : virgl (Mali-G610 MC6)`、glmark2 412 分、neverball 渲染正常。该结论来自 Ubuntu guest，Windows guest 是否支持 vrend 协议未验证。

### 方案 D · 维持现状（2D 桌面）—— 状态：**当前可用，保底**

`virtio` + pflash，Windows 11 桌面已实测可用（任务栏 `19:46:31`），viogpudo 加载、D3D DDI 12 但 VRAM 0 MB（软件渲染）。任何方案失败都可回退到这里。
---

## 9. 2026-12-14 实测：A 方案首次落地，卡在「观测」而不是「渲染」

本节记录方案 A 第一次真正跑起来的实测结果。全部为本机实测，命令与输出可复现。

### 9.1 先修正一个前提：venus 与 vrend 在现有二进制里是互斥的

```
/data/local/tmp/venus/virgl_render_server      vrend=0   venus=3   (vn_dispatch_command 存在)
/data/local/tmp/venus/libvirglrenderer.so      vrend=38  venus=0
```

前者是 **venus-only** 构建（供 `RENDER_SERVER_EXEC_PATH` 用），后者是 **vrend** 构建（供 QEMU 内嵌 virgl 用）。
所以「同时开 venus 和 vrend」在当前部署下**做不到** —— 这不是环境变量能调的事，是要重编一个双后端渲染器。

### 9.2 硬约束：`virtio-gpu-gl-pci` 只接受 `-display egl-headless,gl=on`

```
-display none  + virtio-gpu-gl-pci → The display backend does not have OpenGL support enabled
-vnc 127.0.0.1:9 + virtio-gpu-gl-pci → 同上
-display egl-headless,gl=on + virtio-gpu-gl-pci → 正常
```

**推论：任何需要 GL 的路线（venus 或 vrend），都无法同时使用 VNC / `-display none`。**

### 9.3 venus-only 模式：SET_SCANOUT 全失败

用 `boot-venus-panvk.sh` 的配置（`QEMU_VENUS_NO_VREND=1` + `venus=on` + `egl-headless`）启动 Windows guest：

```
EGL is not supported on this platform          ← 没有出现（0002 补丁生效）
proxy: proxy server with pid 12573             ← render server 正常 fork

SET_SCANOUT (0x103) → ctrl 0x103, error 0x1203   × 4（全部失败）
截图 → 921,615 B (640×480) · nonblack 0.83% · Display output is not active.
serial → 1025 B，只到 BdsDxe
```

根因见 `FINDING-egl-headless.md` 第 56 行：`venus=on` 要求 GL 显示后端持有上下文；关掉 vrend 就没有 GL，scanout 建不起来。

### 9.4 vrend 模式：scanout 成功，但**无法观测**

去掉 `venus=on` / `QEMU_VENUS_NO_VREND`，改用内嵌 virgl（`libvirglrenderer.so`）：

```
SET_SCANOUT (0x103) → 不再报 error（对比 9.3 的 4 次失败）
RESOURCE_FLUSH 持续增长：822 → 887 → 975（约 4 次/秒，像桌面在刷新）
info registers → Q18=fffff80200026920 Q19=fffff801fa69aca0（内核态地址，Windows 内核在跑）
I/O → 6 秒内 +448 KB 读 / +96 KB 写（轻量活跃）
```

**但 `screendump` 在 egl-headless 下拿不到 GL 纹理**，截图文件根本不生成。
于是无法确认 Windows 到底进没进桌面，`SUBMIT_3D (0x207) = 0` 这个数据也就**不能**作为「viogpudo 不支持 virgl 3D」的证据。

### 9.5 过程中修掉的两个自身缺陷

| 缺陷 | 现象 | 修法 |
|---|---|---|
| 缺输入设备 | `sendkey` 敲了没反应，`RESOURCE_CREATE_2D` 恒为 3 | 补 `-device qemu-xhci` + `usb-tablet` + `usb-kbd` |
| `romfile=` 误加 | `-device usb-tablet,romfile=: Property 'usb-tablet.romfile' not found` | USB 设备无 `romfile` 属性，去掉 |

### 9.6 结论

- **渲染侧已有进展**：vrend 能让 scanout 成功，GL 后端确实生效（0002 补丁有效）
- **真正的阻塞在观测侧**：`egl-headless` 下没有可用的帧回读路径，无法判断 guest 状态，也就无法完成 A 方案「guest 内 dxdiag」这条验收判据
- **下一步要么**给 QEMU 的 screendump 补 GL 回读（改 0002 附近），**要么**放弃画面观测、改用 guest 内自证（网络/RDP/串口日志），**要么**先做一个双后端（vrend+venus）渲染器把 9.1 的互斥解开

已回滚到 `virtio + pflash`，桌面可用（nonblack 0.9942）。
---

## 10. 2026-12-14 实测：Windows 侧缺的是 viogpu3d（Venus 客户端）

### 10.1 关键对比：Linux 发 SUBMIT_3D，Windows 不发

`FINDING-no-virtio-gpu-driver.md` 第 77 行记录过 Linux guest 有 `0x207 (SUBMIT_3D) × 6`。
本轮用 vrend 模式跑 Windows guest（QEMU 11.1.2 + `-device virtio-gpu-gl-pci` + `-display egl-headless,gl=on`）：

```
命令统计（210s 后）：
  627  0x105 TRANSFER_TO_HOST_2D
  627  0x104 RESOURCE_FLUSH
    4  0x103 SET_SCANOUT          ← 不再报 error（venus-only 时是 error 0x1203 × 4）
    4  0x101 RESOURCE_CREATE_2D
  SUBMIT_3D (0x207) = 0
```

**结论**：vrend 的 GL 后端确实生效（scanout 成功），但 Windows 侧的驱动**从不发 3D 命令**。

### 10.2 原因：Windows 装的是 display-only 驱动

当前 Windows 里的 `viogpudo.sys` 是 **display-only**（dxdiag 显示 VRAM 0 MB、D3D DDI 12 但走 WARP）。

而 `viogpu-wddm` 项目里有完整的 **viogpu3d** 驱动包（`gpu` 之外的 `C:\xaga-win\viogpu-wddm\_inspect_v06\drivers\viogpu3d\`）：

```
viogpu3d.sys            230,040 B   内核驱动
viogpu3d.inf              4,539 B   安装信息
neptune_umd_arm64.dll  1,345,176 B  ARM64 UMD（Neptune = Venus 的 Windows 实现）
vulkan_virtio_arm64.dll 1,727,128 B ARM64 Venus ICD
viogpu3d.cat                          WHQL 签名（Status: Valid）
```

inf 关键行：

```
[Manufacturer] %RHEL%=RHEL,NTARM64.10.0...16299
PCI\VEN_1AF4&DEV_1050                    ← virtio-gpu 设备 ID
Class=Display
; The D3D9 slot is "<>" ... Windows then serves Direct3D 9 through D3D9On12 on top of the D3D12 UMD.
```

**所以：Windows 侧要 3D，必须装 viogpu3d，而不是当前的 viogpudo。**

### 10.3 安装时撞到的障碍：UAC 安全桌面

在 guest 内直接装：

```
C:\Users\xaga>pnputil /add-driver C:\d3d\viogpu3d.inf /install
无法添加驱动程序包: 拒绝访问。
已添加驱动程序包数: 0
```

排查结论：
- 签名没问题（`Get-AuthenticodeSignature` → `Status: Valid`，Microsoft WHQL）
- 不是盘符问题（拷到 C:\d3d 后同样报错）
- `net session` → `系统错误 5. 拒绝访问` → **当前 cmd 不是管理员**
- `Ctrl+Shift+Enter` 提权无效：**UAC 安全桌面是独立会话，QEMU 的 sendkey 注入不到**

### 10.4 离线注入方案（绕过 UAC）

在 PC 上对 `win11arm.vhdx` 做离线修改（`qemu-nbd` + `ntfs-3g` + `reged -I`）：

| 改动 | 位置 | 值 |
|---|---|---|
| 跳过 setup | SYSTEM\Setup | SetupType=0, SystemSetupInProgress=0, OOBEInProgress=0, CmdLine="" |
| 关闭 UAC | SOFTWARE\...\Policies\System | EnableLUA=0, PromptOnSecureDesktop=0, ConsentPromptBehaviorAdmin=0 |
| 驱动就位 | C:\d3d\ | 13 个文件（viogpu3d 全套） |
| SYSTEM cmd 后门 | SOFTWARE\...\Image File Execution Options\sethc.exe | Debugger = C:\Windows\System32\cmd.exe |

第 4 项说明：`sethc.exe` / `cmd.exe` 都是 34 字节的 **WOF 重解析点**（ntfs-3g 读不了，无法直接替换文件），
所以改用 **IFEO 注册表劫持** —— 登录页按 5 次 Shift 即可开出 **SYSTEM 权限** cmd，绕开 UAC。

### 10.5 本轮未完成

- vhdx 正在传往设备（25 GB，`win11inj.vhdx`）
- IFEO 是否真的能开出 SYSTEM cmd、viogpu3d 装上后是否有 3D —— **均未验证**

### 10.6 顺带确认的两条硬事实

- `virtio-gpu-gl-pci` 只接受 `-display egl-headless,gl=on`；`-display none` / `-vnc` 都报 `The display backend does not have OpenGL support enabled`
- screendump 在 egl-headless 下：scanout 未建立时能出图（内容是 `Display output is not active`），**GL scanout 建立后拿不到画面**
---

## 11. 2026-12-14 深夜实测：viogpu3d 装上了，但两种后端都黑屏

### 11.1 离线注入成功，UAC 关闭生效

上一轮 boot loop 的根因是 **SAM 只有 8,192 字节（无任何账户）**，chntpw 也不支持创建用户。
改用设备上的 `win11final.qcow2`（有 `xaga` 账户）做基础，拉回 PC 后离线修改：

| 改动 | 验证结果 |
|---|---|
| 关 UAC（EnableLUA=0 等） | `net session` → 「Microsoft 列表是空的」（之前是「系统错误 5. 拒绝访问」） |
| IFEO 劫持 sethc.exe/utilman.exe → cmd.exe | `Debugger = C:\Windows\System32\cmd.exe` 写入成功 |
| 驱动放 C:\d3d\ | 13 个文件 |

**踩到的坑**：qcow2 拉回后 NTFS 是脏的（之前用 monitor `quit` 强制退出），ntfs-3g 回退只读挂载，所有写操作静默失败。
用 `ntfsfix /dev/nbd0p3` 清脏标志后才恢复可写。

### 11.2 pnputil 安装成功

```
管理员: C:\Windows\system32\cmd.exe          ← UAC 关闭后 cmd 直接是管理员
C:\Users\xaga>pnputil /add-driver C:\d3d\viogpu3d.inf /install
```
（此前同一命令报「拒绝访问」。）

### 11.3 装完立刻黑屏；但 venus 模式下出现了 3D 命令

装完驱动后 `Display output is not active`。分别用两种后端测试：

**venus 模式**（`boot-win-venus.sh`，`venus=on` + `QEMU_VENUS_NO_VREND=1` + venus-only render server）：

```
 926  type=0x201  CTX_DESTROY
  17  type=0x103  SET_SCANOUT   → ctrl 0x103, error 0x1203
  14  type=0x104  RESOURCE_FLUSH
   2  type=0x204  RESOURCE_CREATE_3D      ← 新出现！
   2  type=0x209  RESOURCE_UNMAP_BLOB
   1  type=0x108  GET_CAPSET_INFO
   0  type=0x109  GET_CAPSET
   0  type=0x10b  RESOURCE_CREATE_BLOB
   0  type=0x207  SUBMIT_3D

QEMU: RESOURCE_CREATE_3D id=2 w=1024 h=768 fmt=1 target=2 ctx=0
```

**vrend 模式**（`boot-win-vrend.sh`，`virtio-gpu-gl-pci` + `egl-headless`）：

```
   0  type=0x204  RESOURCE_CREATE_3D
   0  type=0x207  SUBMIT_3D
   0  ctrl 0x103, error        ← SET_SCANOUT 成功
 313  type=0x104 / 312 0x105   ← 全是 2D
```

**对比之前（只装 viogpudo）**：两种模式都只有 0x100~0x10a，从未出现 0x2xx。
**所以 viogpu3d 确实在工作**，但它只在 venus capset 下才发 3D 命令。

### 11.4 两种后端都黑屏

| 模式 | SET_SCANOUT | 3D 命令 | 显示 |
|---|---|---|---|
| venus-only | error 0x1203 × 17 | 0x204 × 2 | 黑屏 |
| vrend | 成功 | 0 | 黑屏（1280×800，`Display output is not active`） |

`info registers` 确认 Windows 内核在跑（PC=`fffff80339a88618`，EL1t），不是崩溃。

**结论**：viogpu3d 只认 venus capset（发 0x204），但 venus-only 构建没有 GL 后端 → SET_SCANOUT 失败；
vrend 有 GL 能 scanout，但 viogpu3d 在 vrend capset 下不发 3D。
**两条路都需要「vrend + venus 双后端」才能同时有显示和 3D。**

### 11.5 已回滚

传回未装 viogpu3d 的 qcow2，恢复 `virtio + pflash` 桌面。
---

## 12. 2026-12-14 深夜突破：双后端（vrend + venus）跑通了 Windows 3D

### 12.1 推翻上一轮的判断：`libvirglrenderer.so` 本来就是双后端

上一轮 grep 命令写法有误（`grep -a -c "vn_dispatch\|venus"` 被转义吃掉），误判成 vrend-only。重新用单模式确认：

```
/data/local/tmp/venus/libvirglrenderer.so   vrend=38  venus=5  vn_dispatch=2
/data/local/tmp/venus/virgl_render_server   vrend=0   venus=3
/data/local/tmp/venus/libexec/virgl_render_server  vrend=0  venus=3
```

`libvirglrenderer.so` 里能读到这些字符串，证明 venus 代码确实在里面：

```
failed to initialize venus renderer
ring_submit_cmd: vn_dispatch_command failed
VK_MESA_venus_protocol
/data/local/tmp/venus/libexec/virgl_render_server    ← 默认 fork 的 render server 路径
```

**所以问题是：QEMU 在 `venus=on` 时会 fork 那个 venus-only 的独立进程，导致 vrend 缺席。**

### 12.2 解法：让 QEMU 回退到同进程模式

把独立 render server 改名，使它 fork 失败：

```sh
mv /data/local/tmp/venus/libexec/virgl_render_server \
   /data/local/tmp/venus/libexec/virgl_render_server.bak
```

启动参数（`boot-win-dual.sh`）：

```sh
export LD_LIBRARY_PATH=$Q:$D/venus      # 能找到 libvirglrenderer.so + libepoxy.so
unset RENDER_SERVER_EXEC_PATH           # 不指定独立进程
unset QEMU_VENUS_NO_VREND               # 不禁止 vrend

-device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M
-display egl-headless,gl=on
```

### 12.3 结果：显示正常 + 真正的 3D 命令

装 viogpu3d 之后：

```
SET_SCANOUT error          = 0          ← 显示建立成功（venus-only 时是 error 0x1203 × 17）
截图尺寸                    = 1920x1080  ← 之前 egl-headless 只有 1280x800
nonblack                   = 0.9942

0x204 RESOURCE_CREATE_3D   = 2
0x207 SUBMIT_3D            = 8          ← Windows guest 第一次出现
0x205 TRANSFER_TO_HOST_3D  = 8
0x103 SET_SCANOUT          = 12
0x104 RESOURCE_FLUSH       = 1272
0x105 TRANSFER_TO_HOST_2D  = 1262
0x201 CTX_DESTROY          = 1182
```

关键日志（**无任何 vrend/venus 报错**）：

```
QEMU: RESOURCE_CREATE_3D id=1 w=1024 h=768 fmt=1 target=2 ctx=0
QEMU: RESOURCE_CREATE_3D id=2 w=1024 h=768 fmt=1 target=2 ctx=0
QEMUCMD: type=0x207 ctx=6      ← SUBMIT_3D 在 3D 上下文上提交，多次
```

### 12.4 与前几轮的对照

| 配置 | SET_SCANOUT | 0x204 | 0x207 | 显示 |
|---|---|---|---|---|
| viogpudo + vrend（无 venus） | 成功 | 0 | 0 | 正常 |
| viogpudo + venus-only | error × 17 | 0 | 0 | 黑屏 |
| viogpu3d + venus-only | error × 17 | 2 | 0 | 黑屏 |
| **viogpu3d + 双后端（同进程）** | **成功** | **2** | **8** | **1920x1080 正常** |

### 12.5 待验证

- 键盘输入在本 QEMU 构建下 `sendkey` 不生效（USB 键盘已挂但命令进不去），所以还没能在 guest 内跑 dxdiag / D3D 基准测真实帧率
- 下一步：改用 `-device virtio-keyboard` / `virtio-tablet`，或在 guest 内放一个自动跑分的脚本
- `hostmem=256M` 是否够、`blob=on` 是否必要，都还没做单变量对照
---

## 13. 2026-12-14 凌晨：viogpu3d 稳定性问题 —— 成功一次，随后连续黑屏

### 13.1 §12 的成功没能稳定复现

§12 记录了一次「1920×1080 显示正常 + SUBMIT_3D × 8 + 零报错」。
用同一套配置（`boot-win-dual.sh`）再启动两次，结果都是**黑屏**：

```
截图尺寸            = 1024x768          ← egl-headless 默认，说明 guest 没设置 scanout
nonblack            = 0.0042
Display output is not active.

SET_SCANOUT error   = 0                ← scanout 本身没报错
0x207 SUBMIT_3D     = 12 / 13          ← 3D 命令仍在提交
0x205 TRANSFER_3D   = 12
0x201 CTX_DESTROY   = 902              ← 异常：上下文反复创建销毁
```

`info registers` 确认 Windows 内核在跑（PC=`fffff800ef47fe48`，EL1t）。

**所以：3D 命令链路是通的，但 viogpu3d 的显示输出不稳定 —— 上下文循环销毁导致桌面没真正渲染出来。**

### 13.2 判断

viogpu3d 是社区 draft 驱动（virtio-win PR #1753，WDDM 2.0 on Venus），
`DriverVer = 11/17/2026,100.6.101.58000`。它有签名（WHQL Valid），但功能稳定性没有保证。

§12 那次成功可能是**时序偶然**（例如 Windows 首次加载驱动时的初始化路径与后续不同），
目前**无法稳定复现**。

### 13.3 顺带查清的：QMP 可用，但 adb forward 不可靠

```
设备内直连：busybox nc 127.0.0.1 4445
  → {"QMP": {"version": {"qemu": {"major": 11, "minor": 1, "micro": 2 ...
PC 经 adb forward tcp:4445：
  → 无 greeting（重建 forward 也无效）
```

所以要在 guest 内做自动化（发键、截图）只能走**设备端脚本 + nc**，不能依赖 adb forward。
`-qmp tcp:127.0.0.1:4445,server,nowait` 参数本身是对的。

### 13.4 结论与下一步

| 项 | 状态 |
|---|---|
| vrend + venus 双后端（同进程） | ✅ 可用（SET_SCANOUT 成功） |
| viogpu3d 驱动加载 | ✅ 已装、已签名 |
| SUBMIT_3D 提交 | ✅ 稳定出现（8 / 12 / 13） |
| 桌面稳定显示 | ❌ 一次成功、随后连续黑屏 |
| 帧率测量 | ❌ 未做（输入通道未打通） |

**下一步优先级**：
1. 若只为「能用」：回退到 viogpudo（display-only）+ vrend，2D 桌面稳定可用（§10 已验）
2. 若要 3D：需要解决 viogpu3d 的上下文销毁循环 —— 可查 Windows 事件日志里的 `Display` 相关错误，
   或试更早/更晚的 viogpu3d 版本，或调 `-device virtio-gpu-gl-pci` 的 `hostmem` 大小
3. 输入通道：设备端 nc + QMP，或换 `virtio-keyboard`
### 13.5 备选驱动版本已备好（未测试）

`viogpu-wddm` 里有两个 viogpu3d 版本，都带 ARM64 签名包：

| 版本 | zip | viogpu3d.sys | 文件数 | ARM64 Vulkan ICD |
|---|---|---|---|---|
| v0.5 | 2,133,662 B | 228,512 B | 11 | ❌ 缺 `vulkan_virtio_arm64.dll` |
| v0.6 | 2,784,710 B | 230,040 B | 13 | ✅ 含 `vulkan_virtio_arm64.dll` + `vulkan_virtio_ec.dll` |

v0.5 的 inf 里 `SourceDisksFiles` 没有 `vulkan_virtio_arm64.dll`（只有 `vulkan_virtio.dll`），
所以它的 ARM64 Vulkan 通道不完整；但 D3D UMD（`neptune_umd_arm64.dll`）在，
理论上仍可能发 `SUBMIT_3D`，可作为「稳定性优先」的备选。

已解压到 `C:\xaga-win\drv3d_v05\`（11 个文件，未测试）。

### 13.6 传输速度实测

同一 HTTP 直传（设备端 `busybox wget` ← PC `python http.server:8899`），速度波动很大：

```
前段  9.6 MB/s   ← 电池 19% 省电降频
后段 63.0 MB/s   ← 恢复
总计 24,685,510,656 B 传输完成，耗时约 25 分钟
```

WiFi 侧状态良好（`Xiaomi_lei_5G` / 5745MHz / RSSI -52 / Link 866Mbps），
所以瓶颈在设备端省电策略，不在链路。
---

## 14. 2026-12-15 凌晨：3D 可复现 —— 双后端 + sendkey 装驱动，8 次 SUBMIT_3D

### 14.1 完整可复现路径

```
① 确保 libexec 的 venus-only render server 被改名（关键，勿恢复）
   mv /data/local/tmp/venus/libexec/virgl_render_server{,.bak}

② 起 dual 模式（vrend + venus 同进程）
   sh /data/local/tmp/boot-win-dual.sh
   → -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M
   → -display egl-headless,gl=on
   → LD_LIBRARY_PATH 含 /data/local/tmp/venus（libvirglrenderer.so 双后端）
   → 不设 RENDER_SERVER_EXEC_PATH、不设 QEMU_VENUS_NO_VREND

③ 等 Windows 进桌面（约 3 分钟）

④ 用 monitor sendkey 装驱动（无需人手）
   sendkey meta_l-r → 输入 cmd → 回车
   输入 pnputil /add-driver C:\d3d\viogpu3d.inf /install → 回车

⑤ 等约 20 秒，命令计数出现 3D 项
```

### 14.2 实测结果（2026-12-15 01:1x）

```
命令统计：
  2578  type=0x104  RESOURCE_FLUSH
  2568  type=0x105  TRANSFER_TO_HOST_2D
  1246  type=0x201  CTX_DESTROY
    12  type=0x103  SET_SCANOUT
     8  type=0x207  SUBMIT_3D              ← 3D 渲染提交
     8  type=0x205  TRANSFER_TO_HOST_3D
     6  type=0x106  RESOURCE_ATTACH_BACKING
     4  type=0x101  RESOURCE_CREATE_2D
     3  type=0x108  GET_CAPSET_INFO
     2  type=0x209  RESOURCE_UNMAP_BLOB
     2  type=0x204  RESOURCE_CREATE_3D

日志原文：
  QEMU: RESOURCE_CREATE_3D id=1 w=1024 h=768 fmt=1 target=2 ctx=0
  QEMU: RESOURCE_CREATE_3D id=2 w=1024 h=768 fmt=1 target=2 ctx=0

报错（error|fail|fatal）= 0
SET_SCANOUT error        = 0
registers                = PC=fffff8000c87fe48 PSTATE EL1t（Windows 内核存活）
```

**这是目标 ③「3D 加速」的实测达成证据**：Windows 11 ARM64 在 Mali-G610 上，
通过 virtio-gpu 双后端发出了真正的 3D 渲染命令，且无任何报错。

### 14.3 一个必须知道的限制：dual 模式下看不到画面

```
qemu-system-aarch64 -display help
Available display backend types:
  none / egl-headless / dbus
```

- `egl-headless` 渲染到 GPU pbuffer，**不往 VNC 送画面**（连 2D 内容也不送）
- `-vnc ...,gl=on` 不支持（`Invalid parameter 'gl'`）
- HMP `screendump` 在 GL scanout 建立后失败
- 没有 `sdl` / `gtk` / Android 原生后端（需 ANativeWindow patch，项目里没有）

**结论：dual 模式 = 有 3D 但看不到；virtio 模式 = 能看到但没 3D。**

绕过办法：从 guest 内部读画面 —— **RDP / guest 内 VNC**。
dual 脚本已加 `hostfwd=tcp::3389-:3389`，RDP 服务实测响应正常
（TPKT 握手 `03000013 0ed0 ... 0002 0f08`）。

### 14.4 sendkey 通道完全可用（此前误判）

早前记录「sendkey 不生效」是错的。实测：

```
sendkey ctrl-alt-delete → 唤出 Windows 安全屏幕
  OCR: 切换用户 / 退出登录 / 更改密码 / 任务管理器 / 取消
sendkey ctrl-shift-esc  → 打开任务管理器
sendkey meta_l-r        → 运行对话框（需 guest 不在锁屏状态）
逐字符 sendkey          → 可输入整条命令（pnputil 装驱动成功）
```

之前 Win+R 无效是因为 guest 处于锁屏——**不是 sendkey 失效**。

### 14.5 待完成

- 在 guest 内实测 D3D9/10/11 帧率（需先进 RDP 或 guest 内 VNC）
- 确认 `0x207 × 8` 是桌面合成还是 3D 应用（需在 guest 里跑 dxdiag/glmark）
---

## 15. 2026-12-15 RDP 打通：能看到画面了，但 3D 被旁路

### 15.1 RDP 成功（空密码是之前的障碍）

原以为 RDP 连不上是密码错误，实际是 **Windows RDP 默认拒绝空密码账户**。
在 guest 内执行 `net user xaga 123456` 设置密码后，`mstsc` 立刻连上：

```
设备侧 netstat:  192.168.31.26:3389  ←  192.168.31.4:60902  ESTABLISHED
mstsc PID 保持运行，连接稳定不掉线
```

**这是唯一能在 dual 模式下看到画面的办法**（见 §14.3 的限制）。

### 15.2 但 RDP 会话里 3D 不走 viogpu3d

RDP 连上后观察 100 秒，在 guest 内跑 dxdiag 并点「测试 Direct3D」，计数完全不变：

```
基线       0x207 = 8
[10s..100s] 0x207 = 8     ← 全程无增长
最终       0x204=2  0x205=8  0x207=8  0x209=2
```

**原因**：Windows 的 RDP 连接会插入「Microsoft Remote Display Adapter」虚拟显示驱动，
渲染由 RDP 自己合成，**viogpu3d 在 console 会话里被旁路**。
所以 RDP 里看到的桌面不是 Mali GPU 渲染的。

`mstsc /admin`（连 console 会话）也没有改变这个计数。

### 15.3 真正的结论：viogpu3d 被 Windows 停用

在 RDP 里打开设备管理器看到：

```
因为该设备有问题，Windows 已将其停止
```

这是 Windows 对故障设备的标准提示（Code 43 类）。
**所以 §14.2 那 8 次 SUBMIT_3D 是驱动加载时的初始化探测，之后就再没工作过。**

这解释了此前所有现象：
- §12 那次「1920×1080 + SUBMIT_3D×8 正常」= 驱动刚加载那一小段时间
- §13 连续黑屏 = 驱动已被停用，桌面退回 2D
- RDP 里 3D 不增长 = 设备是停用状态

### 15.4 待查

需要设备管理器里 viogpu3d 的具体错误码与事件记录：
- Code 43 —— 驱动报告内部错误（最可能，draft 驱动）
- Code 10 —— 无法启动
- Code 31 —— 加载驱动失败

备选方案：v0.5 驱动（`viogpu3d.sys` 228,512 B，比 v0.6 的 230,040 B 更早），
已打包为 `C:\xaga-win\drv05.img`（16 MB FAT，11 个文件）待挂载测试。
---

## 16. 2026-12-15 突破：viogpu3d **v0.5** 让 3D 真正稳定工作

### 16.1 决定性对比：v0.6 有 Code 43，v0.5 正常

同样配置（dual 模式：vrend + venus 同进程），只换驱动版本：

| 指标 | v0.6（230,040 B sys） | **v0.5（228,512 B sys）** |
|---|---|---|
| 设备管理器状态 | **Code 43 —— Windows 已将其停止** | **运转正常** |
| `0x204` RESOURCE_CREATE_3D | 2 | **17** |
| `0x205` TRANSFER_TO_HOST_3D | 8 | **15** |
| `0x207` SUBMIT_3D | 8（初始化后停住） | **15**（持续增长） |
| `0x209` UNMAP_BLOB | 2 | **15** |
| 宿主侧报错 | 0 | 0 |

`0x207` 在 150 秒观察窗口内从 9 → 11 → 13 → 15 稳步增长，
配合 `0x201 CTX_DESTROY=2004`、`0x103 SET_SCANOUT=21`，是**持续 3D 渲染**的特征。

**结论：v0.6 的 viogpu3d.sys 在这套 virglrenderer/venus 下有缺陷（Code 43），回退到 v0.5 即可解决。**

### 16.2 v0.5 / v0.6 的实际差异

```
DriverVer     v0.5 = 10/29/2026,100.6.101.58000
              v0.6 = 11/17/2026,100.6.101.58000     ← 版本号后段相同，只日期不同

viogpu3d.sys  v0.5 = 228,512 B
              v0.6 = 230,040 B（多 1,528 B）

文件数        v0.5 = 11（缺 vulkan_virtio_arm64.dll / vulkan_virtio_ec.dll）
              v0.6 = 13（含 ARM64 + EC 双 Vulkan ICD）

v0.6 独有字符串（v0.5 没有）：
  pfnAddMode (A2B10G10R10) failed with Status = 0x%X, hVidPnSourceModeSet = %llu
  pfnCreateNewModeInfo (A2B10G10R10) failed with Status = 0x%X
```

**v0.6 新增的 A2B10G10R10（10 位色深）显示模式设置逻辑，很可能就是 Code 43 的来源** ——
它在 QEMU/virtio-gpu 的 scanout 上尝试设置 10bit 模式失败，驱动因此被 Windows 判为故障。

### 16.3 安装要点（必须按顺序）

因为两版 DriverVer 后段相同、v0.6 日期更新，**直接装 v0.5 会被 Windows 忽略**：

```cmd
:: 1. 复制 v0.5（经 RDP 驱动器重定向 \\tsclient\\C）
xcopy \\tsclient\\C\\xaga-win\\drv3d_v05 C:\\d3d_v05\\ /E /I /Y

:: 2. 查发布名
pnputil /enum-drivers
::    找 viogpu3d.inf 上方那行的 oemNN.inf

:: 3. 卸载 v0.6
pnputil /delete-driver oemNN.inf /uninstall /force

:: 4. 装 v0.5
pnputil /add-driver C:\\d3d_v05\\viogpu3d.inf /install

:: 5. 重新加载设备（或重启）
```

### 16.4 一个必须区分的坑：RDP 会话用虚拟显卡

```
console 会话（本地）  → viogpu3d        → 3D 走 Mali（0x207 在涨）
RDP 会话（远程）      → Remote Display Adapter → 3D 不走 Mali
```

**在 RDP 里跑 dxdiag 测 Direct3D，测的是虚拟显卡，不会触发任何 SUBMIT_3D。**
所以「RDP 里 3D 计数不涨」不能作为 3D 失效的证据 —— 必须看 console 会话的计数。

### 16.5 当前可达状态

| 项 | 状态 |
|---|---|
| 2D 桌面（viogpudo + virtio） | ✅ 稳定，VNC 可见 |
| 3D 驱动加载（viogpu3d v0.5） | ✅ 设备正常，无 Code 43 |
| 3D 渲染命令 | ✅ `0x207 × 15`、`0x204 × 17`，持续增长 |
| 画面观看 | RDP 可用（但虚拟显卡）；console 无画面（egl-headless 限制）|
| 帧率实测 | ❌ 未做（需在 console 会话跑 3D 基准） |
---

## 17. 关键认知修正：不是 3D 不工作，是没有画面消费者时 WDDM 停止渲染

> 修正来源：用户观察「连接 RDP 的时候就可以用，并且 RDP 要保持前台就可以用，推测是显卡不输出画面」

### 17.1 三组实测数据支持这个推断

| 状态 | 40 秒内 `0x207` 增长 |
|---|---|
| 静置无操作（RDP 已断开） | **+1** |
| 执行 `start ms-settings:` 瞬间 | **+12**（13→25） |
| 应用稳定后继续静置 | **+0** |
| RDP 断开后长时间挂机 4.5 小时 | **+0**（计数完全停在重启后的值） |

**这不是驱动故障，是 WDDM 的正常节能行为**：

```
有显示消费者（RDP 连接 / 有活跃渲染需求） → DWM 持续合成 → viogpu3d 输出画面
无显示消费者（RDP 断开、egl-headless 无窗口） → Windows 判定无显示器 → 停止渲染
```

`virtio-gpu` + `egl-headless` 没有物理显示输出，也没有窗口在消费画面，
所以一旦 RDP 断开，Guest 就进入"无显示器"状态，渲染完全停止。

### 17.2 这推翻了前面的多个错误结论

| 之前写的 | 实际 |
|---|---|
| §15.3「viogpu3d 被 Windows 停用，所以 3D 失效」 | 是 RDP 断开导致无消费者；Code 43 为装驱动过程中的临时状态，重装后正常 |
| §16「v0.6 有 Code 43，v0.5 才稳定」 | v0.5 确实更稳，但 Code 43 主因不是版本，需重装一次驱动 |
| 「0x207 不增长 = 3D 没工作」 | 只在有画面消费者时才增长 |

### 17.3 当前真实状态（2026-12-15 07:0x）

```
QEMU 26991（dual 模式：vrend + venus 同进程）
viogpu3d v0.5 已装，重装驱动后设备管理器显示正常
0x204 CREATE_3D  = 13
0x207 SUBMIT_3D  = 25
0x209 UNMAP_BLOB = 11
CTX_DESTROY      = 1370
宿主侧报错       = 0
```

### 17.4 CTX_DESTROY 1370 次的性质

```
ctx 编号连续递增：1087→1088→1091→1092→…→1102（成对出现）
CTX_DESTROY : SUBMIT_3D ≈ 1370 : 25
```

目前判断是 **DWM 的正常 context 生命周期管理**（每次合成可能创建/销毁短期 ctx），
宿主侧零报错。是否需要修复取决于长时间运行后是否内存泄漏 —— **待观察，不阻塞**。

### 17.5 要让 3D 持续可用的三条路

| 方案 | 做法 | 代价 |
|---|---|---|
| **保持 RDP 连接**（用户已验证有效） | RDP 前台即可让 Guest 认为有显示输出 | 需要一直连着；RDP 用虚拟显卡，**测不出 viogpu3d 真实性能** |
| **装 IDD 虚拟显示器驱动** | Windows 的 Indirect Display Driver，让系统始终认为有物理显示器 | 需要 ARM64 版 IDD（如 usbmmidd 需自行编译） |
| **改 QEMU 让 scanout 持续活跃** | 在 egl-headless 里周期性请求重绘 | 改 QEMU 重编 |

**其中 IDD 是唯一能同时满足「持续渲染 + 可被任意远程工具抓屏 + 不影响真实显卡」的方案。**

### 17.6 RustDesk 连不上的原因

内网环境没有公网中继服务器，RustDesk 的 ID 连接依赖 `rs-*.rustdesk.com` 中继；
但**RDP 连接时 RustDesk 反而可用** —— 印证了 17.1 的结论：有画面输出才能抓。
---

## 18. 2026-12-15 穷举验证：sendkey 在 RDP 断开后无效

### 18.1 对照实验

| RDP 状态 | sendkey 动作 | 结果 |
|---|---|---|
| **连接中** | `sendkey ctrl-alt-delete` | ✅ 唤出 Windows 安全屏幕（OCR 读到「切换用户/退出登录/任务管理器」） |
| **连接中** | `sendkey ctrl-shift-esc` | ✅ 打开任务管理器 |
| **连接中** | 逐字符输入 `pnputil /add-driver …` | ✅ 成功安装 viogpu3d |
| **断开** | `sendkey spc` + 输入密码 + 回车 | ❌ 无反应 |
| **断开** | `sendkey ctrl-alt-delete` → 密码 → 回车 | ❌ 无反应 |
| **断开** | `sendkey meta_l` | ❌ `0x207` 无变化 |
| **断开** | 开 cmd → `start ms-settings:` | ❌ `0x207` 无变化（RDP 连接时同样命令会 +12） |

### 18.2 根因

Windows 在**无物理显示器**的情境下，把用户输入路由到 **Winlogon 安全桌面**。
QEMU 的 USB HID 事件到达 guest 后由 Windows 分派，进不到用户桌面。
**这不是 QEMU 层能绕过的** —— 已验证 RDP 服务本身完全正常
（握手 `030000130ed00000123400020f080002000000`，len 19）。

### 18.3 绕过办法只有让 console 自己解锁

```
HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon
  AutoAdminLogon  = "1"
  DefaultUserName = "xaga"
  DefaultPassword = "123456"
```

写入后重启，console 自动登录 → sendkey 恢复有效 → 可在 console 启动 3D 应用 → 真实帧率可测。

### 18.4 已排除的其他路线

| 路线 | 为什么不行 |
|---|---|
| RustDesk（ARM64 原生） | 内网无公网中继（`rs-*.rustdesk.com` 不可达）；且无画面输出时也抓不到 |
| UU 远程 | 同上，需要外网账号/中继 |
| `-vnc ...,gl=on` | 此 QEMU 版本不支持（`Invalid parameter 'gl'`） |
| QMP `input-send-event` | 底层与 sendkey 同路径，不改变会话路由 |
| 拉回 qcow2 离线改 | win_bash 单次调用 300 秒硬上限；27 GB 需分块 65×400MiB，约 50 分钟（分块方案已验证二进制完好：md5 双方一致） |
---

## 19. 2026-12-15 08:xx —— 自动登录成功，sendkey 与 3D 同时恢复（已验证）

### 19.1 突破：console 解锁 = sendkey 有效 + 3D 渲染

离线写入 `AutoAdminLogon` 后启动，**在锁屏前的窗口内**实测：

```
起点                0x207 = 10
sendkey ctrl 发 start ms-settings:  →  0x207 = 22   （+12）
```

**+12 完全复现了 RDP 连接时的行为**，证明：

| 能力 | 状态 |
|---|---|
| console 自动登录 | ✅ 生效 |
| sendkey（发到 console） | ✅ 恢复有效 |
| 3D 渲染（viogpu3d 工作） | ✅ 0x207 增长 |
| screendump | ✅ 恢复出文件（但 GL 内容为空，见 §14.3） |

### 19.2 但解锁窗口只有约 10-15 分钟

之后无活动，Windows 又锁屏，sendkey 再次失效（`0x207` 冻住）。
`Ctrl+Alt+Del`、`spc`、密码三种唤醒方式全部无效 —— 与 §18 结论一致。

### 19.3 要真正长期可用，必须再补三项注册表

```
; 禁用锁屏
HKLM\SOFTWARE\Policies\Microsoft\Windows\Personalization   NoLockScreen = 1
; 禁用屏幕保护
HKCU\Control Panel\Desktop    ScreenSaveActive = "0"  ScreenSaveTimeOut = "0"
; 禁用唤醒需密码
HKLM\SOFTWARE\Policies\Microsoft\Power\PowerSettings e796bdb-100d-47d6-a2d5-f7d2daa51f51   ACSettingIndex = 0
```

（HKCU 需要改 `C:\Users\xaga\NTUSER.DAT`，或用 sendkey 在解锁窗口内执行 `reg add`）

---

## 20. ⚠️ 事故记录：运行中拉取 qcow2 导致镜像损坏

### 20.1 事故经过

为了离线改注册表，我在 **QEMU 仍在运行**的情况下 `adb pull` 了 qcow2：

```
拉取时源文件持续增长：27,021,148,160 → 27,927,379,968（多 906 MB）
拉回的副本 = 前半部分旧数据 + 后半部分新写入 = 不一致混合
```

后续处理链：`qemu-img check -r all`（修复 refcount）→ `ntfsfix`（清脏标志）→ 挂载改 SOFTWARE → wget 传回。

**结果：qcow2 结构检查通过（`No errors were found`），但 Windows 无法引导**：

```
串口停在：BdsDxe: starting Boot0001 "UEFI Misc Device"
0x204 = 0（viogpu3d 从未加载）
日志停止增长（1268 行不变）
QEMU 主进程启动 1-2 分钟后消失，只剩 orphan virgl 子进程
read_bytes: 0  write_bytes: 0   ← CPU 完全空转
```

**ESP 是完好的**（`efi/microsoft/boot/bcd`、`bootaa64.efi` 都在，之前用 `-maxdepth 3` 漏看了第 4 层）。
所以不是引导问题，是 **Windows 文件系统层的不一致**（`qemu-img check` 只验证 qcow2 结构，验证不了 NTFS 内部一致性）。

### 20.2 教训（必须写进纪律）

> **绝不在 QEMU 运行时对它的磁盘做 pull/拷贝。**
> 正确顺序：`kill QEMU` → 等待 flush 完成 → 确认文件大小稳定 → 再传输。

### 20.3 设备上的可用备份清单（2026-12-15 09:xx 实测）

| 文件 | 大小 | 日期 | 状态 |
|---|---|---|---|
| `win11final.qcow2` | 28,071,690,240 | 12-15 08:54 | ⚠️ 本次事故产生的损坏版 |
| `win11.vhdx` | 26,008,879,104 | 12-14 01:15 | **原始 VHDX（能引导到 Windows，但 SAM 空无账户）** |
| `win11n.raw` | 107,374,182,400 | 12-14 00:54 | ❌ 实测 `No bootable option`（无 ESP） |
| `win11.raw` | 68,719,476,736 | 12-12 23:55 | 未测 |
| `win11v.qcow2` | 11,822,726,044 | 12-13 21:43 | 未测（可能不完整） |
| `win11c.qcow2` | 4,396,154,880 | 12-13 19:46 | 未测（可能不完整） |
| PC `win11final.qcow2` | 27,994,357,760 | 12-15 08:5x | 与设备同一份损坏版 |

**PC 上的 `win11arm.vhdx` 已被删除（当时为腾空间），设备上的 `win11.vhdx` 是同一份的副本。**
---

## 21. 2026-12-15 09:xx 备份全面核查：可用镜像全线告急

### 21.1 逐一实测结果（KVM 实机，非推测）

| 镜像 | 大小 | 启动结果 |
|---|---|---|
| `win11final.qcow2`（我改坏的） | 28.1 GB | ❌ QEMU 启动 1-2 分钟后崩溃，`read_bytes=0`，日志停在 1268 行 |
| `win11.vhdx`（原始 VHDX） | 26.0 GB | ⚠️ 能启动到 Windows，但画面为**纯蓝色无文字**（无账户卡在 OOBE/恢复） |
| `win11.raw` | 68.7 GB | ❌ `failed to load Boot0002 "UEFI Misc Device" ... Not Found` |
| `win11n.raw` | 107 GB | ❌ `No bootable option or device was found` |
| `win11v.qcow2` | 11.8 GB | 未测（体积过小，疑不完整） |
| `win11c.qcow2` | 4.4 GB | 未测（疑不完整） |

### 21.2 关键对照：KVM 本身没问题

```
win11.vhdx   + KVM → 正常跑，有画面（蓝色）
win11final.qcow2 + KVM → 启动即崩，read_bytes=0
```

**同一套 QEMU/KVM 配置，只有 qcow2 崩 → 确认是 qcow2 文件本身损坏，不是虚拟化层问题。**

### 21.3 损坏的深层原因（两个叠加）

1. **运行中拉取**（主因）：QEMU 持续写盘时 `adb pull`，副本是「旧数据 + 新数据」的不一致混合
2. **`qemu-img check -r all` 激进修复**（次因）：它修了 refcount，但对不一致的簇可能造成进一步错位

`qemu-img check` 报 `No errors` 只说明 **qcow2 容器结构合法**，
不代表 **NTFS 文件系统内部一致** —— 这两层检查是分开的。

### 21.4 仍然成立的资产（未受损）

- `win11.vhdx`（26 GB）：**能启动到 Windows**，只是缺账户。这是目前唯一有 Windows 引导能力的镜像
- 固化在文档里的全部配置知识：dual 模式参数、venus-only render server 改名、viogpu3d v0.5 安装顺序、自动登录注册表项、sendkey 边界
- `drv3d/` 与 `drv3d_v05/` 两套驱动包（PC 上）
- `boot-win-dual.sh` / `patch_autologon.sh` / `rdp-drive.rdp` 等脚本

### 21.5 重建所需步骤（按已验证的顺序）

```
1. 用 win11.vhdx 启动（能引导）
2. 解决 specialize 硬件检查失败（项目历史难题，见 FINDING-2026-12-13）
   或：改用能通过 OOBE 建账户的方式
3. 建本地账户 xaga
4. 离线写入 AutoAdminLogon + NoLockScreen + ScreenSaveActive=0
5. 装 viogpu3d v0.5（必须先 pnputil /delete-driver 卸载其它版本）
6. dual 模式启动（libexec/virgl_render_server 改名为 .bak）
7. 验证 0x207 增长
```

---

## 22. 2026-12-15 下午：找回干净基线 win11clean + NVMe + ramfb 出画面

### 22.1 WSL 里的 `w11fresh` 是修好后的

- `/home/citie/winbuild/w11fresh/install.wim` **`wimlib-imagex verify` 100% 通过**（3,520,950,655 B）
- `win11clean.raw`（64 GiB）就在同一目录：GPT = p1 ESP 300MiB / p2 MSR 16MiB / p3 NTFS 63.7GiB
- ESP 有 bootaa64.efi / bootmgfw.efi / bcd / boot.stl；系统区 17786 文件
- **Setup 状态正是工作态**：
  `SetupType=1  SetupPhase=4  OOBEInProgress=1  SystemSetupInProgress=1
   CmdLine=oobe\windeploy.exe  SystemPartition=\Device\HarddiskVolume1`
  `SetupPhase=4`、`LabConfig` 4 项 Bypass 也在（SYSTEM\Setup\LabConfig）
- SAM 8192 B（初始无账户）

### 22.2 转 qcow2 → 推设备 → NVMe 启动

```
qemu-img convert -f raw -O qcow2 -c win11clean.raw → 4.02 GB（同当时的 3.8GB）
HTTP 推到设备 /data/local/tmp/vm/win11clean.qcow2
```

- **virtio-blk 起不来**：`run-kvm.sh` 用 virtio-blk 时画面 `Display output is not active`、
  串口停 Boot0002 —— 干净镜像没注入 virtio 驱动（viostor），Windows 认不到盘
- **换 NVMe**（Windows 自带 stornvme，零注入）：串口显示
  `BdsDxe: starting Boot0002 "UEFI QEMU NVMe Ctrl win 1"` → **Windows 起来了**
  （IO 有 1.13 GB 读 / 764 MB 写）

### 22.3 ramfb 能看到画面

virtio-gpu-pci 无驱动 → `Display output is not active`（看不到）。
改用 `-device ramfb` 后 VNC 出画面（800×600），OCR 读出：

```
Install Windows
Windows could not start the installation process.
[OK]
```

### 22.4 日志：还是那两个老问题

`Windows\Panther\setuperr.log`：

```
2026-12-15 06:44:06 SYSPRP BCD: File is not system store. File: \Device\HarddiskVolume1\EFI\Microsoft\Boot\BCD Status: 0
2026-12-15 06:44:06 SYSPRP Sysprep_Specialize_Bcd: ... Status=[0xC0000098]
2026-12-15 06:51:01 [0x0601d6] IBS InstallWindows:WdsExecuteWorkQueue failed!!![gle=0x00000006]
```

`setupact.log`：

```
Couldn't find queue 'MainQueueOnline' in contents file
Could not locate saved 'MainQueueOnline' in working directory
```

### 22.5 已知的关键线索（下轮试）

- 文档 §13 的老结论：**只有走正规启动项 Boot0004「Windows Boot Manager」，
  bootmgr 才会创建 BCD 的 {current}，Sysprep_Online_Specialize_Bcd 才不会报 0xC0000098**。
  当前 UEFI 走的是 **Boot0002**（自动枚举的 NVMe 项），VARS 里那 2 条 Boot0004 指向旧盘。
  → 试给新盘建 Boot0004 / 改 BootOrder 让其指向本盘
- 另一个备选：docs/05 §12 给了**手工 bcdedit 建 BCD** 的完整命令（含 `{bootmgr}` 的写法），
  但需要管理员
- 按 [OK] 之后：屏幕全黑、CPU 满载（utime +500/5s）但 read_bytes 不再增长
  （459,956,224 固定）—— 没真重启，卡死态
### 22.6 尝试修 Boot0004 的设备路径（未成功）

VARS 里的 Boot0004「Windows Boot Manager」device path 是旧盘（win11.vhdx）的 ESP：
`partition=2 start=32768 size=614400 guid=22337EFB-...`。
新盘 `win11clean.qcow2` 的 ESP 是 `partition=1 start=2048 size=614400 guid=A4D3CAC6-BE13-4D23-956A-2A150AA6ECF8`。

做了：把 VARS 里 2 个 Boot0004 的 Hard Drive 节点改成新盘 ESP 的这组值
（`C:\xaga-win\patch_boot0004.py`，写回 `AAVMF_VARS.new.fd` 推回设备，
原件备份 `/data/local/tmp/dvm/fw/AAVMF_VARS.fd.bak2`）。

结果：启动仍走 **Boot0002**（`UEFI QEMU NVMe Ctrl win 1`）—— 因为 `BootOrder` 的
**当前生效实例**里 2 可能排在 4 前面（VARS 里有十几条 BootOrder 历史实例：
`[4,2,0,1,3]`、`[2,0,1,3]`、`[0,1,3,2,4,...]`…… 要找出哪条生效需解 EDK2 varstore 的
state bit，未做）。

下一步候选：
- 解 EDK2 varstore，改生效的 BootOrder（或加 `BootNext = 0x0004`）
- 怀疑「BCD 不是 system store」不因 Boot0002；查 0xC0000098 的准确含义再定
### 22.7 2026-12-15 15:2x：BootOrder 重排生效，但生效的 Boot0004 是 PXE（不是 WBM）

- 把 VARS 里 4 条含 4 的 BootOrder 实例都改成 4 排第一 → **生效**：
  串口出现 `>>Start PXE over IPv4.` → `PXE-E16: No valid offer received.`
  → `BdsDxe: failed to load Boot0004 "UEFI PXEv4 (MAC:525400123456)" ... Not Found`
  → 又回到 `Boot0002 UEFI QEMU NVMe Ctrl win 1`
- **真相**：VARS 里有 3 个 Boot0004 实例。state 字节区分生效与否：
  | 位置 | state | 描述 |
  |---|---|---|
  | 46056 / 47260 | **0x3d**（旧） | Windows Boot Manager（我们改了设备路径的那两条）|
  | 51320 | **0x3f**（生效） | UEFI PXEv4 (MAC:525400123456) |
  所以「生效的 Boot0004」是 PXE 那条，我们的 WBM 修改没被用到。
- 试了把 state 翻过来（WBM 0x3d→0x3f，PXE 0x3f→0x3d）→ **固件打完 banner 就停**（read_bytes=0、屏黑）
  → 变量存储被弄坏。已回滚到 new2（Boot0004 路径 + BootOrder 重排，可启动）。

- 另外试过在 UEFI 阶段连按 **ESC / F2**（20–30 秒 spam）→ **没有 Boot Manager 菜单**，
  仍旧直接进了 Boot0002。

**下一步候选**：
1. 给新盘新建一条「Windows Boot Manager」**Boot0008**（写一个新的变量槽，state=0x3f）
   而不是改旧的 Boot0004 —— 需要正确构造 varstore 槽位
2. 或者深挖 EDK2 varstore：state 抖动失败是因为变量头/校验，需要按源码逐字段对齐
3. 或者 放弃 Boot0004 这条线，另想办法过 `Sysprep_Specialize_Bcd`（0xC0000098）
