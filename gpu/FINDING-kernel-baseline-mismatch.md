# 重要：换内核前必须核实的一件事 —— 内核基线可能不匹配

> 2026-12-11。这条发现改变了「换内核」方案的风险评估，**换内核前必读**。

---

## 1. 结论

设备当前跑的内核（`Pandora-26w08d`）与 `XagaForge/android_kernel_xiaomi_mt6895` 分支 `17.0`
**不是同一套代码**。直接拿 XagaForge 17.0 编译刷入，**可能丢掉 blob 支持**，
导致 venus 连设备枚举都做不到 —— 比现在更糟。

---

## 2. 证据

### 2.1 设备实际报告的 virtio-gpu 能力

```
[drm] features: +virgl +edid +resource_blob +host_visible
[drm] features: +context_init
```

有 `resource_blob` 和 `host_visible`。

### 2.2 XagaForge 17.0 源码里的 GET_PARAM 实现

`drivers/gpu/drm/virtio/virtgpu_ioctl.c`：

```c
switch (param->param) {
case VIRTGPU_PARAM_3D_FEATURES:
	value = vgdev->has_virgl_3d == true ? 1 : 0;
	break;
case VIRTGPU_PARAM_CAPSET_QUERY_FIX:
	value = 1;
	break;
default:
	return -EINVAL;          /* ← 其他参数一律不支持 */
}
```

**只认两个参数。**

### 2.3 XagaForge 17.0 的 uapi 头文件

`include/uapi/drm/virtgpu_drm.h`：

```c
#define VIRTGPU_PARAM_3D_FEATURES 1
#define VIRTGPU_PARAM_CAPSET_QUERY_FIX 2
```

**只有这两个**。没有 `RESOURCE_BLOB`(3)、`CONTEXT_INIT`(4)、`CROSS_DEVICE`(5)、
`HOST_VISIBLE`(6)、`GUEST_VRAM`(7)。

### 2.4 这意味着什么

Mesa 的 venus 后端在 `virtgpu_init_params()` 里硬性要求四个参数：

```c
const uint64_t required_params[] = {
   VIRTGPU_PARAM_3D_FEATURES,
   VIRTGPU_PARAM_CAPSET_QUERY_FIX,
   VIRTGPU_PARAM_RESOURCE_BLOB,      // ← XagaForge 17.0 没有
   VIRTGPU_PARAM_CONTEXT_INIT,       // ← XagaForge 17.0 没有
};
```

任何一个取不到就 `return VK_ERROR_INITIALIZATION_FAILED`，
venus 设备**根本无法初始化**。

而设备当前的 Pandora 内核显然实现了这些（否则之前不可能枚举出
`Virtio-GPU Venus (Mali-G610 MC6)`）。

---

## 3. 为什么会这样

两种可能，都需要核实：

| 可能 | 说明 |
|---|---|
| **A. Pandora 内核基于不同基座** | Pandora 是另一个团队的内核（版本串 `-Pandora-26w08d`），可能基于 MTK 官方 5.10 树并自行 backport 了 blob 支持，与 XagaForge 17.0 无关 |
| **B. XagaForge 有更新的分支** | 我们看的是 `17.0`，可能 `lineage-24.0` 或其它分支才有完整 blob 支持 |

设备内核是 `5.10.247-android12-9`，而 XagaForge 17.0 对应 Android 17 的 GKI。
**版本号与分支对不上**，更倾向可能 A。

---

## 4. 换内核前必须做的核实（按顺序）

### 4.0 已排除的候选（实测过，不要浪费时间）

| 仓库 | 分支 | 内核版本 | `VIRTGPU_PARAM` 数量 | 有 blob 支持 |
|---|---|---|---|---|
| `XagaForge/android_kernel_xiaomi_mt6895` | `17.0` | 5.10.x | 2 | ❌ |
| 同上 | `master` | **5.10.269** | 2 | ❌ |
| 同上 | `16.0` / `15.0` / `lineage-24.0` / `main` | — | 0（文件不存在） | ❌ |
| `xiaomi-mt6895-devs/android_kernel_xiaomi_mt6895` | `lineage-24.0` | — | 2 | ❌ |

**全部排除。** 这些树的 `virtio_gpu_getparam_ioctl()` 都是：

```c
switch (param->param) {
case VIRTGPU_PARAM_3D_FEATURES: ...
case VIRTGPU_PARAM_CAPSET_QUERY_FIX: ...
default:
	return -EINVAL;          /* 没有 RESOURCE_BLOB / CONTEXT_INIT / HOST_VISIBLE */
}
```

注意 `master` 是 **5.10.269**，与设备 `5.10.247` 同属 5.10 系列、版本最接近，
但**依然没有 blob 支持** —— 说明「找到 5.10 树」还不够，必须验证到参数级。

### 4.1 找到设备当前内核的真实源码

优先级：

1. **问 Pandora 内核的作者/发布渠道** —— 版本串里明确写了 `build-user@Pandora`，
   说明有明确的构建者。这是最快的路。
2. 在 XagaForge 的其它分支里找：
   ```sh
   # 检查每个分支的 virtgpu uapi 是否含 RESOURCE_BLOB
   curl -s "https://raw.githubusercontent.com/XagaForge/android_kernel_xiaomi_mt6895/<branch>/include/uapi/drm/virtgpu_drm.h" | grep PARAM
   ```
   候选分支：`17.0`、`16.0`、`lineage-24.0`、`main`
3. 查 `xiaomi-mt6895-devs/android_kernel_xiaomi_mt6895`（`lineage-24.0` 分支）
4. 查 `LineageOS/android_kernel_xiaomi_mt6895`

### 4.2 判定标准（硬性）

选定的源码树必须同时满足：

```sh
# 1) uapi 里有这两个参数
grep -E "VIRTGPU_PARAM_RESOURCE_BLOB|VIRTGPU_PARAM_HOST_VISIBLE" \
     include/uapi/drm/virtgpu_drm.h

# 2) ioctl 里真的实现了
grep -A20 "virtio_gpu_getparam_ioctl" drivers/gpu/drm/virtio/virtgpu_ioctl.c | \
     grep -E "RESOURCE_BLOB|HOST_VISIBLE"

# 3) 有 udmabuf 驱动源码
ls drivers/dma-buf/udmabuf.c

# 4) Kconfig 里有 CONFIG_UDMABUF
grep -A6 "config UDMABUF" drivers/dma-buf/Kconfig
```

**四条全过，才能作为编译基座。** 少一条都不要刷。

### 4.3 保底方案：只改配置，不换代码

如果找到的源码与设备内核版本号完全一致（`5.10.247-android12-9`），
那就只改配置（加 `CONFIG_UDMABUF=y`），不动任何代码 —— 风险最小。

**这是首选。** 换整个内核树是最后手段。

---

## 5. 另一个可能绕开换内核的方向（待验证）

Mesa 的 `virtgpu_init_params()` 里，blob 的内存来源有两种：

```c
val = virtgpu_ioctl_getparam(gpu, VIRTGPU_PARAM_HOST_VISIBLE);
if (val) {
   gpu->bo_blob_mem = VIRTGPU_BLOB_MEM_HOST3D;      // ← 当前走这条
} else {
   val = virtgpu_ioctl_getparam(gpu, VIRTGPU_PARAM_GUEST_VRAM);
   if (val) {
      gpu->bo_blob_mem = VIRTGPU_BLOB_MEM_GUEST_VRAM;  // ← 这条可能不需要 udmabuf
   }
}
```

如果 guest 走 `GUEST_VRAM`，blob 的内存来自 **guest 自己的 RAM**
（`VIRTGPU_BLOB_MEM_GUEST_VRAM`），宿主侧只是把 guest 的 iov 挂上去：

```c
// hw/display/virtio-gpu-virgl.c
if (cblob.blob_mem != VIRTIO_GPU_BLOB_MEM_HOST3D) {
    ret = virtio_gpu_create_mapping_iov(...);   /* 用 guest 的 scatter-gather */
}
```

而 virglrenderer 也支持这个类型：

```c
case VIRGL_RENDERER_BLOB_MEM_GUEST_VRAM:
   break;
```

**如果这条能走通，就不需要 udmabuf，也不需要换内核。**

未知项：guest 的 `VIRTGPU_PARAM_HOST_VISIBLE` 当前返回真（dmesg 有 `+host_visible`），
所以永远走 `HOST3D` 分支。要让它走 `GUEST_VRAM`，需要
`HOST_VISIBLE` 返回假而 `GUEST_VRAM` 返回真 —— 这又要改 guest 内核。

所以这条路**也绕不开内核**，只是换了个改法（改 getparam 返回值，比加 udmabuf 简单得多）。
记下来作为备选：**如果 udmabuf 方案受阻，可以试「让 HOST_VISIBLE 返回 0、GUEST_VRAM 返回 1」**。

---

## 6. 当前状态

| 项 | 状态 |
|---|---|
| 渲染器侧准备（dma_heap + API30 + udmabuf 路径） | ✅ 已完成 |
| 宿主内核缺 `CONFIG_UDMABUF` | ✅ 已确认 |
| 设备内核源码来源 | ❌ **未找到匹配的**，XagaForge 17.0 不匹配 |
| 设备连接 | ❌ 无线调试已关闭，无法继续实测 |

**下一步取决于能否拿到与设备内核版本一致的源码树。**
在拿到之前，不要刷任何自编内核 —— 有把 venus 从「能枚举」退化成「不能枚举」的风险。
