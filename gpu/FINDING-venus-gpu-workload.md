# venus 真实 GPU 负载：进展与当前卡点

> 2026-12-09。vulkaninfo 全量通过，但带 fence 的 GPU 提交仍失败。

---

## 已经确认可用的

### 完整 vulkaninfo（含设备属性与扩展）

```
GPU id = 0 (Virtio-GPU Venus (Mali-G610 MC6))
Device Properties and Extensions:
	deviceName        = Virtio-GPU Venus (Mali-G610 MC6)
	driverName        = venus
```

这不是只枚举——完整 `vulkaninfo` 会创建 VkDevice、查询全部属性、
枚举扩展和队列族。说明**设备创建路径是通的**。

---

## 修掉的一个真 bug：AHB 的 fd 被当成 dma_buf

### 现象

`vkmark` 一跑就崩，render server 变僵尸：

```
virgl_render_server: vkr: mem dma_buf_size 0 < blob_size 4096
FORTIFY: pthread_mutex_lock called on a destroyed mutex
```

### 根因

`src/venus/vkr_device_memory.c` 的 Android 分支确实调了 AHB 分配器
（0001 补丁的 `vkr_ahb_alloc`），但之后**仍把类型标成 DMABUF**：

```c
#if defined(__ANDROID__) && !defined(ENABLE_GBM_ALLOCATION)
args->ret = vkr_ahb_alloc(physical_dev, alloc_info, &gbm_bo, &local_import_info);
...
#endif
valid_fd_types = 1 << VIRGL_RESOURCE_FD_DMABUF;   /* ← 仍标 DMABUF */
```

导出时按 DMABUF 做尺寸检查，而 **AHB 的 fd 不支持 lseek，返回 0**：

```c
const off_t dma_buf_size = lseek(fd, 0, SEEK_END);
if (dma_buf_size < 0 || (uint64_t)dma_buf_size < blob_size) {
    close(fd); return false;      /* ← 失败 */
}
```

上层拿不到 blob → 后续释放路径撞已销毁的 mutex → abort。

### 修法

0011 补丁：`VKR_ALLOW_ZERO_SIZE_FD=1` 时跳过尺寸检查。
修复后 `dma_buf_size 0` 错误消失，**render server 不再崩**。

---

## 当前卡点：venus 的 fence 提交失败

### 现象

自写的无 WSI 基准（纯显存拷贝，绕开 dmabuf 交换链）：

```
Device: Virtio-GPU Venus (Mali-G610 MC6)
FAIL vkCreateFence(dev,&fci,NULL,&f) -> -1        (-1 = VK_ERROR_OUT_OF_HOST_MEMORY)
```

换成 `vkQueueWaitIdle` 也一样：

```
FAIL vkQueueWaitIdle(q) -> -1
```

`vkmark` 的 `vk::Device::waitIdle` 报 `OutOfHostMemory` 是同一个根。

### 怀疑

0009 补丁（解决 EDK2 死等 fence）是**无条件**立即完成 fence 的。
但 venus 命令（带 `VIRTIO_GPU_FLAG_INFO_RING_IDX`）用**自己的 ring**，
必须靠真实 fence 判断主机处理进度。立即完成等于骗 guest 说"已经处理完"，
实际主机还没处理 → 后续 fence/等待操作全部失败。

### 已准备好但还没验证的修法

0012 补丁：只在命令**不带** `VIRTIO_GPU_FLAG_INFO_RING_IDX` 时才立即完成 fence。

```c
if (nv && strcmp(nv,"0") != 0 &&
    !(cmd->cmd_hdr.flags & VIRTIO_GPU_FLAG_INFO_RING_IDX)) {
    virtio_gpu_process_fenceq(g);
}
```

这样 EDK2 / 2D 命令仍立即完成（固件不卡），venus 命令走正常 fence 路径。

**QEMU 已重编，但设备掉线，还没跑过验证。**

---

## 补丁总表（更新）

| 编号 | 作用 | 状态 |
|---|---|---|
| 0001 | virglrenderer AHB 分配器 | ✅ |
| 0002 | QEMU Android EGL | ✅ |
| 0003 | 绕过 KVM SVE 缺陷 | ✅ |
| 0004 | venus 时带 NO_VIRGL | ✅ |
| 0005 | 不注册 get_egl_display 回调 | ✅ |
| 0006 | 不公布 VIRGL capset | ✅ |
| 0007 | 隐藏 blob 特性（无效，已改默认关） | ⚠️ |
| 0008 | fence 立即完成（时机错，被 0009 取代） | ⚠️ |
| 0009 | 入队后完成 fence（EDK2 卡死的真修复） | ✅ |
| 0010 | Android 优先 OPAQUE | ✅ |
| **0011** | **AHB fd 跳过尺寸检查** | ✅ 已验证 |
| **0012** | **fence 立即完成只对 2D 命令** | ⏳ 待验证 |

---

## 下一步

1. 设备恢复后跑 `0012` 的验证（`/tmp/gpubench 50`）
2. 如果 fence 通了，`vkmark` 的 WSI 路径可能还要单独处理
   （它用 dmabuf 交换链，Android 上走 AHB 可能仍需适配）
3. 性能数据要等上面通了才能测

---

## 设备掉线说明

2026-12-09 02:20 起手机完全 ping 不通（不只是 adbd）。
可能是负载过高或 WiFi 断开，需要人工检查。
