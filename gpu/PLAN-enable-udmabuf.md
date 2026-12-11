# 实施：给 xaga 内核打开 `CONFIG_UDMABUF`

> 目的：让 venus 的 blob 能作为 KVM guest RAM 使用，从而拿到第一帧。
> 前置诊断见 [`FINDING-venus-needs-udmabuf.md`](FINDING-venus-needs-udmabuf.md)。

---

## 1. 为什么必须这么做

QEMU 拿到 venus blob 后执行：

```c
// hw/display/virtio-gpu-virgl.c
memory_region_init_ram_ptr(mr, OBJECT(mr), "blob", size, data);
memory_region_add_subregion(&b->hostmem, offset, mr);
```

`memory_region_init_ram_ptr()` 要求这段内存**能作为 KVM guest 物理内存**。
普通 dma-buf 的页由 GPU 驱动持有，不在内核线性映射里，KVM 无法为它建 stage-2 映射
—— 这就是「只有第一页（页表页）可写，4096 之后 Bad address」的原因。

`udmabuf` 把 memfd 的页（来自 page cache）转成 dma-buf，KVM 就能正常映射。

内核源码 `drivers/dma-buf/Kconfig` 的原文：

```
config UDMABUF
	bool "userspace dmabuf misc driver"
	default n
	depends on DMA_SHARED_BUFFER
	depends on MEMFD_CREATE || COMPILE_TEST
	help
	  A driver to let userspace turn memfd regions into dma-bufs.
	  Qemu can use this to create host dmabufs for guest framebuffers.
```

最后一句就是我们的场景。

---

## 2. 现状核对（全部实测）

| 项 | 值 | 是否满足 |
|---|---|---|
| 设备内核 | `5.10.247-android12-9-Pandora-26w08d` | — |
| `CONFIG_UDMABUF` | `# CONFIG_UDMABUF is not set` | ❌ |
| `/dev/udmabuf` | 不存在 | ❌ |
| `/proc/kallsyms` 里 udmabuf 符号 | 0 个 | ❌ |
| `CONFIG_DMA_SHARED_BUFFER` | `y` | ✅ |
| `CONFIG_MEMFD_CREATE` | `y` | ✅ |
| `CONFIG_EXPERT` | `y` | ✅ |
| 内核源码里的 `drivers/dma-buf/udmabuf.c` | 存在，8369 字节 | ✅ |
| Makefile 挂载 | `obj-$(CONFIG_UDMABUF) += udmabuf.o` | ✅ |

**结论：源码、依赖、编译挂载全就绪，只差在配置里写一行。**

---

## 2.35 ⚠️ 重大修正：virtio-gpu 是模块，内核本体不用重编

完整分析见 [`FINDING-virtio-is-module.md`](FINDING-virtio-is-module.md)。

在 Pandora `Image`（39.3 MB 内核本体）里统计字符串：

| 字符串 | 次数 |
|---|---|
| `virtio` | 73（全部来自核心与无关子系统） |
| `virtio_ring` | 1 |
| `virtio_pci` | **0** |
| `virtio_gpu` | **0** |
| `virtgpu` | **0** |

配置侧完全印证：

```
CONFIG_VIRTIO=y                    ← 核心内建
CONFIG_VIRTIO_FS=y
# CONFIG_VIRTIO_PCI is not set     ← 关
# CONFIG_DRM_VIRTIO_GPU is not set ← 关
```

**结论：virtio-gpu 以 `.ko` 模块形式加载，不在 boot.img 里。**

### 这改变了什么

| 原计划 | 修正后 |
|---|---|
| 重编整个内核 + 刷 boot.img | **可能只需加一个 `.ko` 模块** |
| 需要完全匹配的内核源码 | 需要匹配的 `Module.symvers` |
| 失败会开不了机 | 失败只是模块加载不上 |

### 两个候选方案

| 方案 | 配置项 | Kconfig 类型 | 说明 |
|---|---|---|---|
| A | `CONFIG_UDMABUF` | `bool` | memfd → dma-buf，页在 shmem page cache（KVM 能映射） |
| B | `CONFIG_VIRTIO_DMA_SHARED_BUFFER` | **`tristate`** | virtio 资源 → dma-buf |

**B 天生支持模块，模块化门槛更低。**
但它解决的是「virtio 资源转 dma-buf」，与「页要能被 KVM 映射」不完全等同 ——
udmabuf 的关键优势是页来自 shmem page cache。两个都值得试。

### 设备连上后的第一件事

```sh
# 如果 udmabuf.ko 已经存在，问题就从「需要编译」变成「为什么没加载」
adb shell su -c 'ls -la /vendor/lib/modules/ | grep -iE "virtio|udmabuf|dma"'

# 看厂商模块的 vermagic（这是能加载所需的版本串）
adb shell su -c 'modinfo /vendor/lib/modules/virtio_gpu.ko 2>/dev/null | head'
```

---

## 2.4 已拿到 Pandora 内核刷机包（2026-12-11）

用户提供了 `Kernel-Pandora-5.10-26w08d-120358.zip`（AnyKernel3 包）。
完整分析见 [`FINDING-pandora-kernel-package.md`](FINDING-pandora-kernel-package.md)。

### 关键结论

| 项 | 结果 |
|---|---|
| 包类型 | AnyKernel3 刷机包（**不是源码**） |
| `Image.gz` 里的版本串 | `5.10.247-android12-9-Pandora-26w08d` —— **与设备完全一致** |
| 内嵌配置 | 6710 行，但头部是 `5.10.101` + `# CONFIG_DRM_VIRTIO_GPU is not set` |
| 内嵌配置是否可信 | ❌ **是 GKI 基线，不是实际构建配置**（与镜像自相矛盾） |
| 镜像符号 | 已 strip，`udmabuf`/`virtgpu_gpu_getparam` 都搜不到 |
| `shmem_read_mapping_page` | ✅ 在导出符号表里（模块可引用） |

### 从内嵌配置读到的核心选项

```
CONFIG_MODVERSIONS=y
# CONFIG_MODULE_SIG is not set
CONFIG_DMA_SHARED_BUFFER=y
CONFIG_MEMFD_CREATE=y
```

**`MODVERSIONS=y` 让「编个 .ko 直接 insmod」这条路走不通** ——
需要与内核完全一致的 `Module.symvers`，而这个包不是源码树，拿不到。

（好消息是 `MODULE_SIG` 未开，只要解决 MODVERSIONS 就能加载。）

### 这个包的实际价值

| 能做 | 不能做 |
|---|---|
| ✅ **提供刷入路径**（AnyKernel3 流程完整可用） | ❌ 改不了 `CONFIG_UDMABUF`（无源码） |
| ✅ **作为回退基线**（刷坏了刷回它） | ❌ 提取不了 `Module.symvers` |
| ✅ 确认内核身份与版本串 | ❌ 不能用于重编（配置是假的） |
| ✅ 参考基线选项 | |

### 下一步

**在动任何内核之前，先验证这个包能正常刷入并开机。** 这是唯一回退保障。

然后找 Pandora Team 的源码仓库 —— 线索：
版本串 `5.10.247-android12-9-Pandora-26w08d`、构建者 `build-user@Pandora`、
团队 Pandora Team、编译器 Pandora clang 18.1.8。

---

## 2.5 ⚠️ 先核实内核基线（否则别刷）

**重要**：`XagaForge/android_kernel_xiaomi_mt6895` 分支 `17.0` **与设备当前内核不是同一套代码**。

实测证据：

| 项 | 设备实际 | XagaForge 17.0 源码 |
|---|---|---|
| dmesg features | `+resource_blob +host_visible +context_init` | — |
| `VIRTGPU_PARAM_RESOURCE_BLOB` | 支持 | ❌ 未定义 |
| `VIRTGPU_PARAM_CONTEXT_INIT` | 支持 | ❌ 未定义 |
| `virtgpu_drm.h` 参数数量 | 至少 6 个 | 只有 2 个 |

Mesa 的 `virtgpu_init_params()` 硬性要求四个参数
（`3D_FEATURES`、`CAPSET_QUERY_FIX`、`RESOURCE_BLOB`、`CONTEXT_INIT`），
任何一个取不到就 `VK_ERROR_INITIALIZATION_FAILED`。

**所以刷 XagaForge 17.0 会让 venus 从「能枚举」退化成「不能枚举」。**

换内核前必须找到与设备版本（`5.10.247-android12-9`）一致的源码树，
判定标准见 [`FINDING-kernel-baseline-mismatch.md`](FINDING-kernel-baseline-mismatch.md) §4.2。

**首选方案是「只改配置不换代码」** —— 找到版本完全一致的源码树，
只加 `CONFIG_UDMABUF=y`，不动任何代码。

---

## 3. 要改的文件

源码：`XagaForge/android_kernel_xiaomi_mt6895`，分支 `17.0`。

设备配置在 **fragment** 文件里（不是完整 defconfig）：

```
arch/arm64/configs/vendor/xaga.config
```

该文件只有 52 行，按功能分块（Camera / Charger / Display / Fingerprint / Lpm /
Product / Sound / Thermal / Touchscreen），**没有**任何 dmabuf 相关项 —— 全部继承自
`gki_defconfig`。

### 改动

在文件末尾（或新开一个 `# dmabuf` 分块）加：

```
# dmabuf
CONFIG_UDMABUF=y
```

注意：

- 必须是 `=y`。`Kconfig` 里是 `bool`，写成 `=m` 会编译成模块，
  虽然也能用，但开机时序上不如内置稳妥。
- **不要**顺手打开 `CONFIG_DMABUF_HEAPS_SYSTEM`（当前是 `is not set`）。
  udmabuf 不需要它，改了会扩大变量面。

---

## 4. 编译

按项目已有流程（[`../docs/02-build-and-sign.md`](../docs/02-build-and-sign.md)、
[`../docs/07-vendor-boot-swcodec.md`](../docs/07-vendor-boot-swcodec.md)）。

工具链：设备内核是用 **Pandora clang 18.1.8** 编的，
源码树里通常带 `prebuilts/`，优先用树内工具链，避免版本漂移。

关键点：

1. 编译产物是 **boot.img**（或 vendor_boot，取决于该机型内核放哪）。
   设备当前 `uname` 显示的是 Pandora 内核，说明 boot 分区里就是它。
2. **必须保留原 boot.img 备份**，这是唯一的回退路径。
3. 编译前先确认 fragment 真的生效：
   编完在 `out/` 的 `.config` 里 `grep CONFIG_UDMABUF`，必须是 `=y`。
   如果还是 `is not set`，说明 fragment 没被 include，要查 `build.config` 里的
   `PRE_DEFCONFIG_CMDS` / `POST_DEFCONFIG_CMDS`。

---

## 5. 验证

刷入并重启后，按顺序验证：

```sh
# 1) 配置生效
zcat /proc/config.gz | grep UDMABUF
# 期望：CONFIG_UDMABUF=y

# 2) 设备节点存在
ls -la /dev/udmabuf
# 期望：crw-rw---- ... /dev/udmabuf

# 3) 符号存在
grep -c udmabuf /proc/kallsyms
# 期望：非 0

# 4) 边界测试 —— 这是关键判据
#    期望：offset 4096 及之后全部写成功，输出「全部探测点都写成功」
sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
         VN_PERF=no_fence_feedback /home/ubuntu/mapprobe 1

# 5) 出分
sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
         VN_PERF=no_fence_feedback \
         MESA_VK_WSI_DEBUG=sw XDG_RUNTIME_DIR=/tmp \
         xvfb-run -a -s '-screen 0 640x480x24' \
         vkmark --size 320x240 -b :duration=2
```

第 4 步是分水岭：**如果 1 MiB 全部可写，venus 就通了。**

---

## 6. 回退

刷回备份的 boot.img 即可。这是本操作唯一的风险面，
而项目已经在做同类操作（tee、vendor_boot），流程成熟。

---

## 7. 如果第 4 步仍然失败

说明还有第二层问题，按这个顺序查：

1. QEMU 是否真的走了 udmabuf 分支。
   `virgl_renderer_resource_map()` 里有 `mem->udmabuf_fd >= 0` 的判断，
   如果 udmabuf 可用，venus 侧会优先用它（`vkr_udmabuf_get_fd_info_from_allocation_info`）。
   我们的 dma_heap 补丁走的是 `mem->gbm_bo` 分支，**两者不冲突但要确认走的是哪条**。
   在 `vkr_device_memory_export_blob()` 里加一行打印 `mem->udmabuf_fd` 即可。

2. 如果 udmabuf 不可用导致仍走 dma_heap 直出，则需要改成
   **先 memfd_create → 写入 → udmabuf 转 dma-buf → 导入 Mali**。
   这条路径更接近上游设计，也是 DroidDeck 之外的另一条可选实现。

---

## 8. 这一步在整个目标里的位置

```
[已完成] 宿主 dma_heap 分配 + 导入 Mali        ✅
[已完成] venus 协议链路（blob/map/submit）      ✅
[已完成] 宿主大小/类型全部正确                  ✅
[当前]   dma-buf → KVM guest RAM（udmabuf）     ← 只差这一步
[下一步] vkmark 出分
[再下一步] Windows ARM64 guest 装 viogpu3d
[最终]   DXVK 跑 D3D9/10/11
```
