# Pandora 内核没有 virtio-gpu 驱动 —— 但这不影响 venus

> 2026-12-11。
>
> ## ⚠️ 重要纠正
>
> 本文最初的结论「这改变了 KVM 路线的可行性评估」是**错的**。
>
> **host 内核不需要 virtio-gpu 驱动** —— QEMU 是用户态程序，virtio-gpu
> 设备由 QEMU 自己实现，不需要 host 内核有任何驱动。
>
> 之前引用的 `[drm] features: +virgl +edid +resource_blob +host_visible`
> 是 **guest（Ubuntu ARM64）的 dmesg**，不是 host 的。
> Ubuntu 内核（6.x）自带完整的 virtio-gpu + blob 支持。
>
> **所以 venus 路线完全可行**，本文下面的分析只说明「host 内核很干净」，
> 不构成任何障碍。
>
> 保留原文是为了记录排查过程，但结论请看本节。

---

## 1. 事实

对 `pandora-kernel/Image`（39,282,760 字节，未压缩）做字符串搜索：

| 字符串 | 出现次数 |
|---|---|
| `virtio_gpu` | **0** |
| `virtgpu` | **0** |
| `virtio-gpu` | **0** |
| `virgl` | **0** |
| `resource_blob` | **0** |
| `context_init` | **0** |
| `DRM_VIRTIO` | **0** |
| `drm_virtio` | **0** |
| `virtio_gpu_driver` | **0** |
| `virtio_gpu_init` | **0** |
| `hostmem` / `host_visible` | **0** |
| `blob_mem` | **0** |
| `virtio_pci` | **0** |

而 virtio 核心是有的：

```
virtio, virtio_add_status, virtio_break_device, virtio_check_driver_offered_feature,
virtio_config, virtio_config_changed, virtio_device, virtio_driver, virtio_fs,
virtio_map_queues, virtio_max_dma_size, virtio_ring, virtio_set, ...
（共 73 个 virtio* 字符串）
```

DRM 核心也在：

```
drm_gem_shmem  × 20
drm_gem_prime  × 6
```

**结论：virtio 核心编进了内核，但 virtio-gpu 和 virtio-pci 驱动完全不存在。**

设备上 `/vendor/lib/modules/`（222 个模块）也没有 `virtio_gpu.ko` / `virtio_pci.ko`。

---

## 2. 这产生一个矛盾

之前的测试记录里有：

```
[drm] features: +virgl +edid +resource_blob +host_visible
[drm] features: +context_init

venus enumerates: Virtio-GPU Venus (Mali-G610 MC6) api 1.4.307
vkAllocateMemory 成功（3 种 memory type）
0x10c (RESOURCE_CREATE_BLOB) × 3
0x208 (RESOURCE_MAP_BLOB) × 3
0x207 (SUBMIT_3D) × 6
```

**这些都需要 virtio-gpu 驱动存在。**

而内核 Image 里没有这个驱动，设备模块目录里也没有。

### 唯一解释

**当时加载了外部的 `virtio_gpu.ko`**（push 到 `/data/local/tmp` 后 `insmod`）。

设备多次重启后，`/data/local/tmp` 里的文件已经不在（实测只剩脚本和库，没有 `.ko`）。

### 那个 .ko 从哪来

本地全盘搜索 `virtio_gpu*.ko` 无结果。可能来源：

1. 从某个支持 blob 的内核源码编的（但 upstream 5.10.247 的 virtio_gpu 没有 blob 支持）
2. 从其他项目拿的预编译模块
3. 从设备原厂固件的其他分区提取的

**来源目前不明，且已丢失。**

---

## 3. 这对 KVM 路线意味着什么

venus 路线需要的完整链条：

| 环节 | 状态 |
|---|---|
| 厂商 Mali Vulkan 驱动 | ✅ 有（`/vendor/lib64/egl/mt6895/libGLES_mali.so`） |
| venus 用户态（virglrenderer + render server） | ✅ 有（`/data/local/tmp/venus2/`，已编译） |
| QEMU（支持 venus） | ✅ 有（`/data/local/tmp/qemu-a64/`） |
| **guest 侧 virtio-gpu 驱动（带 blob）** | ❌ **缺失** |
| **host 侧 udmabuf（blob 映射）** | ⚠️ 编好了，加载崩溃 |
| guest 系统（Ubuntu ARM64） | ✅ 有（`u2510.raw` 8.6 GB） |

**两个内核模块都是障碍，其中 virtio-gpu 完全缺失。**

### virtio-gpu 的 blob 支持从哪来

Linux 5.13 才引入 `RESOURCE_CREATE_BLOB`。upstream 5.10.247 没有：

```sh
$ grep -rn 'resource_create_blob\|RESOURCE_CREATE_BLOB' drivers/gpu/drm/virtio/*.c
（无输出）
```

Pandora 内核（5.10.247）也没有。

**所以要自己移植 blob 支持到 5.10 的 virtio_gpu 驱动** —— 这是几百行的移植工作，
而且需要同时改 `virtgpu_drv.h` / `virtgpu_vq.c` / `virtgpu_object.c` /
`virtgpu_ioctl.c` / `virtgpu_gem.c` 等多个文件。

---

## 4. 三条路的重新评估

### 路 A：继续 venus（原计划）

需要完成：
1. 移植 blob 支持到 virtio_gpu（5.13 → 5.10）→ **数百行，多个文件**
2. 解决 udmabuf 加载崩溃 → 已有源码和 CRC，卡在 vermagic/工具链
3. 解决 4096 字节 backing 边界 → **根因未确定**

**难度：极高。三个独立的技术障碍，其中两个根因未明。**

### 路 B：vmvga + 宿主侧 DXVK（AtlasVM 式）

AtlasVM 的架构（已完整分析）：
- QEMU 侧自写 `vmware_vga_dxvk.c`（2D 加速）
- DXVK 跑在宿主（Android 侧）
- 通过 memfd 注入 headless WSI
- **完全不需要 guest 侧的 Vulkan 驱动，也不需要 blob / udmabuf**

**障碍**：宿主侧 DXVK 是 glibc，Mali Vulkan 是 bionic，ABI 不通。
解法是 libhybris 桥接（MaliBridge / Mavk 用的就是这条）。

**难度：高，但障碍单一（ABI 桥接），且 AtlasVM 的实现细节已摸清。**

### 路 C：换内核

找一个自带 virtio-gpu + blob 的内核。但：
- 必须适配 xaga（MT6895）
- Pandora 是唯一验证可用的自定义内核
- XagaForge 各分支都缺 blob

**难度：不可控。**

---

## 5. 结论（已纠正）

**这段原结论是错的。** host 内核不需要 virtio-gpu 驱动。

正确的结论是：

- host 内核只需要 `virtio` 核心（已有）+ QEMU 用户态实现 virtio-gpu
- guest 内核（Ubuntu 6.x）自带 virtio-gpu + blob 支持
- **venus 路线的真正障碍只有 udmabuf（host 侧 KVM 内存映射）**

原文保留：

**KVM + venus 路线在当前内核上不可行，除非完成 virtio-gpu 的 blob 移植。**

这与我之前几轮的判断（「内核侧障碍已收敛到 udmabuf 单点」）**不一致** ——
那个判断基于「virtio-gpu 驱动存在且支持 blob」的假设，
而这个假设现在被证伪。

### 我之前错在哪

1. 把 dmesg 里的 `+resource_blob` 当成了 Pandora 内核的固有特性，
   实际上那是临时加载的外部模块输出的。
2. 没有及早验证「virtio-gpu 驱动从哪来」，而是直接跳到了「udmabuf 是唯一障碍」。

### 建议

| 选项 | 建议 |
|---|---|
| 继续 venus | 只在愿意投入 virtio-gpu blob 移植时选 |
| 转 vmvga | **推荐** —— 障碍单一，AtlasVM 已证明可行 |
| 转 TCG | 已有一半成果（参数基线、开箱脚本），但无 GPU 加速 |

---

## 6. 仍然有效的成果（不会白费）

| 成果 | 复用价值 |
|---|---|
| 从 Image 提取 CRC 的方法与脚本 | 任何内核模块编译都能用 |
| WSL 交叉编译内核模块的完整流程 | 同上 |
| 12 个编译障碍的解法 | 同上 |
| `udmabuf-patched.c`（4 处修改） | 换内核后可直接用 |
| venus 用户态库（已编译） | 换内核后可直接用 |
| QEMU + guest 镜像 | 所有路线共用 |
| AtlasVM 三层架构的完整分析 | vmvga 路线的实施依据 |

---

## 7. 下一步

**需要设备在线才能验证的事**：

1. `adb shell ls /data/local/tmp/*.ko` —— 确认 virtio_gpu.ko 是否真的丢了
2. `adb shell lsmod | grep virtio` —— 确认当前加载了哪些 virtio 模块
3. `adb shell ls /vendor/lib/modules | grep -i virtio` —— 再确认一次模块目录

如果确认 virtio_gpu.ko 确实不存在，则：
- venus 路线需要先解决 virtio-gpu 驱动问题
- 建议转向 vmvga 路线
