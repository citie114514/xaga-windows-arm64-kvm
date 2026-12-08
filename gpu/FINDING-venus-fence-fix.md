# 突破：venus 下 guest 成功启动，内核识别到 VENUS capset

> 2026-12-08。补丁 0009 修复了 EDK2 固件卡死，guest 首次在 venus 设备下正常启动。

---

## 卡了这么久的真凶：fence 永不完成

### 完整证据链

**① QEMU trace 看命令序列**

```
virtio_gpu_features virgl 0
virtio_gpu_cmd_get_display_info
virtio_gpu_cmd_res_create_2d res 0x1, fmt 0x2, w 640, h 480
virtio_gpu_cmd_res_back_attach res 0x1
virtio_gpu_cmd_set_scanout id 0, res 0x1, w 640, h 480, x 0, y 0
virtio_gpu_cmd_res_back_detach res 0x1
virtio_gpu_fence_ctrl fence 0x0, type 0x107     ← 停在这里，没有 resp
```

**② monitor 看 guest PC**

```
PC=000000006fdf74a8   （三次采样完全不变）
0x6fdf74a8:  d53be040  mrs x0, cntvct_el0
0x6fdf74ac:  d65f03c0  ret
0x6fdf74b0:  "Metr" ... "omonEdexASSERT" ...
```

地址在 768MB RAM 顶端 —— EDK2 的 DXE 会重定位到高内存，紧邻 `ASSERT`
字符串 → **是 UEFI 固件在忙等，不是 guest 内核**。

**③ screendump 帧缓冲**

全黑（640×480 只有一个灰像素）→ 固件没画出任何东西，不是停在启动菜单。

**④ 根因**

```c
/* virglrenderer: src/virglrenderer.c */
int virgl_renderer_create_fence(int client_fence_id, ...)
{
   if (state.vrend_initialized)
      return vrend_renderer_create_ctx0_fence(fence_id);
   return EINVAL;              /* ← NO_VIRGL 下永远 EINVAL */
}
```

```c
/* QEMU: hw/display/virtio-gpu-virgl.c */
ret = virgl_renderer_create_fence(cmd->cmd_hdr.fence_id, 0);
if (ret) {
    qemu_log_mask(LOG_GUEST_ERROR, "...create_fence error...");
}                              /* ← 只记日志，fence 永不完成 */
```

固件等 fence → 死循环。

---

## 0009 为什么能修好（0008 为什么不行）

0008 在 `virtio_gpu_virgl_process_cmd()` 里直接调 `virgl_write_fence()`，
**无效**，因为那条命令此时还没进 fenceq：

```c
/* virtio-gpu.c: virtio_gpu_process_cmdq() */
vgc->process_cmd(g, cmd);                          /* ← 0008 在这里调，fenceq 是空的 */
...
if (!cmd->finished) {
    QTAILQ_INSERT_TAIL(&g->fenceq, cmd, next);     /* ← 之后才入队 */
}
```

0009 改成**入队之后**调 `virtio_gpu_process_fenceq(g)`，它会把队列里
所有 fence 用 `VIRTIO_GPU_RESP_OK_NODATA` 回复并释放。

---

## 修复后的效果

trace 里出现了 `virtio_gpu_fence_resp`，然后命令序列循环推进：

```
virtio_gpu_fence_ctrl fence 0x0, type 0x107
virtio_gpu_fence_resp fence 0x0          ← 完成了
virtio_gpu_cmd_res_unref res 0x1
virtio_gpu_features virgl 0
...（下一轮）
```

串口从 **544 字节** 涨到 **52 KB**，guest 完整启动到 systemd。

### guest 内核看到的东西（关键）

```
[drm] pci: virtio-gpu-pci detected at 0000:00:04.0
[drm] Host memory window: 0x8000000000 +0x10000000
[drm] features: +virgl +edid -resource_blob +host_visible
[drm] features: +context_init
[drm] number of scanouts: 1
[drm] number of cap sets: 1
[drm] cap set 0: id 4, max-version 0, max-size 160      ← id 4 = VIRTIO_GPU_CAPSET_VENUS
[drm] Initialized virtio_gpu 0.1.0 for 0000:00:04.0 on minor 0
fb0: virtio_gpudrmfb frame buffer device
```

**`cap set 0: id 4` 就是 VENUS**。guest 侧已经能看到 venus capset，
`/dev/dri/card0` 也建出来了。

---

## 补丁总表

| 编号 | 作用 |
|---|---|
| 0001 | virglrenderer AHB 分配器（Android 硬件缓冲） |
| 0002 | QEMU 加 Android EGL 初始化路径 |
| 0003 | 绕过 MediaTek KVM 的 SVE 缺陷 |
| 0004 | venus 时带 `VIRGL_RENDERER_NO_VIRGL` |
| 0005 | venus-only 时不注册 `get_egl_display` 回调 |
| 0006 | venus-only 时不公布 VIRGL/VIRGL2 capset |
| 0007 | venus-only 时不公布 RESOURCE_BLOB 特性 |
| **0009** | **venus-only 时命令入队后立即完成 fence** |

（0008 是无效的中间尝试，保留作记录）

---

## 还没验证的

guest 里还没跑过 `vulkaninfo`。需要：
1. 加网卡 + 端口转发，SSH 进 guest
2. guest 里装 `mesa-vulkan-drivers` + `vulkan-tools`
3. `VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.aarch64.json vulkaninfo`

预期看到 `Virtio-GPU Venus (Mali-G610)`。

---

## 顺带：C 和 A 两个方向都试过了，都是否定结论

**C（调 hostmem）**：64M / 256M / 512M 表现完全一样，
`rchar` 都停在 ~135 MB。hostmem 大小不是原因。

**A（换新内核）**：Ubuntu 25.10（内核 6.17）和 24.04（6.8）表现一样，
都卡在同一处。**因为卡点在固件，不在内核** —— 换内核当然没用。
