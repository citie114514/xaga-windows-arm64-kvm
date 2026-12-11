# 关键差异：XagaForge 5.10 树不支持 blob，Pandora 内核支持

> 2026-12-11。这条决定了「能不能用 XagaForge 头文件编 udmabuf 模块」。

---

## 1. 事实

### 1.1 XagaForge 的 virtgpu 驱动没有 blob 支持

拉取 `XagaForge/android_kernel_xiaomi_mt6895` 分支 `master`（内核 5.10.269）的
`drivers/gpu/drm/virtio/virtgpu_drv.h`（12,691 B，398 行）：

```sh
$ grep -c "blob" virtgpu_drv.h
0
```

**完全没有 blob 相关结构。** 具体缺什么：

| 应有 | XagaForge 5.10 |
|---|---|
| `struct virtio_gpu_object_vram` | ❌ 无 |
| `struct virtio_gpu_object_shmem` 的 blob 字段 | ❌ 无 |
| `virtio_gpu_cmd_resource_create_blob()` | ❌ 无 |
| `virtio_gpu_cmd_resource_map_blob()` | ❌ 无 |
| `has_resource_blob` / `has_host_visible` 设备标志 | ❌ 无 |
| `VIRTGPU_PARAM_RESOURCE_BLOB` 等参数 | ❌ 无 |

对应地，`virtgpu_ioctl.c` 的 `virtio_gpu_getparam_ioctl()` 只认两个参数：

```c
switch (param->param) {
case VIRTGPU_PARAM_3D_FEATURES: ...
case VIRTGPU_PARAM_CAPSET_QUERY_FIX: ...
default:
	return -EINVAL;
}
```

### 1.2 设备上的 Pandora 内核支持 blob

设备 dmesg：

```
[drm] features: +virgl +edid +resource_blob +host_visible
[drm] features: +context_init
```

`+resource_blob` 和 `+host_visible` 都在。

而且之前实测 venus 能枚举、能分配内存、能创建 blob（`0x10c` 三次），
说明 guest 侧 blob 路径是完整可用的。

### 1.3 结论

**两者不是同一套 virtgpu 代码。**

Pandora 内核是在某个更新的基座上 backport 了 blob 支持
（很可能来自 Android 13/14 的 GKI 或 MTK 官方更新），
而 XagaForge 5.10 树停留在没有 blob 的年代。

---

## 2. 这影响什么

### 2.1 好消息：不影响 udmabuf 模块

`udmabuf` 在 `drivers/dma-buf/`，与 virtgpu **完全独立**。
它只用：

```
dma_buf_export / dma_buf_fd / dma_buf_map_attachment / ...
misc_register / misc_deregister
sg_alloc_table_from_pages / sg_free_table
shmem_read_mapping_page
```

这些符号我们已在 Pandora `Image` 里逐个确认存在（12/14，缺的 2 个是内联/类型名）。

**所以用 XagaForge 的头文件编 udmabuf 模块，理论上是可行的** ——
因为 udmabuf 不碰 virtgpu 的任何结构体。

### 2.2 风险：头文件的其他部分可能不一致

虽然 udmabuf 本身不用 virtgpu 结构，但它会间接 include 大量内核头：

```c
#include <linux/cred.h>
#include <linux/device.h>
#include <linux/dma-buf.h>
#include <linux/highmem.h>
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/memfd.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/shmem_fs.h>
#include <linux/slab.h>
#include <linux/udmabuf.h>
```

这些头里的**结构体布局**必须与 Pandora 内核一致，否则模块加载后会内存错乱。

主要风险点：

| 头文件 | 风险 | 说明 |
|---|---|---|
| `linux/dma-buf.h` | **中** | `struct dma_buf_ops` 的成员顺序/数量变了会崩 |
| `linux/miscdevice.h` | 低 | `struct miscdevice` 很稳定 |
| `linux/shmem_fs.h` | 低 | `shmem_read_mapping_page` 签名稳定 |
| `linux/udmabuf.h` | 低 | 只有 ioctl 结构体，很稳定 |

**`dma_buf_ops` 是最大风险** —— 它在不同内核版本间加过成员。

### 2.3 怎么降低风险

**方法一：用 `Module.symvers` + 运行时验证**

即使头文件不完全匹配，如果模块能加载且 `dmesg` 没有 oops，
基本就说明结构体布局兼容（因为 `dma_buf_ops` 只在导出 dma-buf 时才被调用）。

**方法二：从设备上抓真实头文件**

Android 设备上通常没有 `/usr/include`，但可以从：
- `/sys/kernel/` 下的 BTF（如果开了 `CONFIG_DEBUG_INFO_BTF`）
- 厂商源码包

```sh
# 查是否支持 BTF（能拿到真实结构体布局）
adb shell su -c 'ls -la /sys/kernel/btf/vmlinux'
```

如果存在，可以用 `bpftool btf dump file /sys/kernel/btf/vmlinux format c`
导出全部结构体定义 —— **这是最可靠的头文件来源**。

---

## 3. 修正之前的判断

之前我说「virtio-gpu 是模块」，这一点仍然成立（`Image` 里没有 `virtio_pci`/`virtio_gpu` 字符串）。

但要说清楚：**Pandora 的 virtio_gpu.ko 是支持 blob 的版本，
不能用 XagaForge 的 virtgpu 源码编** —— 那会编出一个没有 blob 的驱动。

**我们只需要 udmabuf.ko，不需要 virtio_gpu.ko**，所以这个限制不影响目标。

---

## 4. 更新后的行动顺序

| 步骤 | 依赖 | 说明 |
|---|---|---|
| 1 | 设备在线 | 查 `/vendor/lib/modules/` 是否有 `udmabuf.ko` |
| 2 | 设备在线 | 查 `/sys/kernel/btf/vmlinux` 是否存在（头文件最佳来源） |
| 3 | 设备在线 | 从现有 `.ko` 提取 `__versions` 拿 CRC |
| 4 | 1–3 完成 | 编 `udmabuf.ko` 并 `insmod` |
| 5 | 4 成功 | 重跑 `venus_mapprobe`，期望 1 MiB 全部可写 |

**第 2 步是新增的，而且很关键** —— 如果 BTF 可用，头文件问题直接解决。
