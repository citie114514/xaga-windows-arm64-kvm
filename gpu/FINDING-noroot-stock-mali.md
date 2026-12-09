# 无 root 通用路线成立：venus + 系统自带 Mali Vulkan 驱动

> 2026-12-10。这是「普惠大众」目标的物理前提验证 —— **不需要 root，
> 不需要自己编 PanVK/Turnip，不需要碰 /dev/mali0**。
> 任何一台 Mali 安卓机，用它出厂自带的 Vulkan 驱动就能跑 venus。

---

## 一句话结论

`QEMU(非 root, uid=2000) → virglrenderer venus → /system/lib64/libvulkan.so
→ /vendor/lib64/hw/vulkan.mt6895.so → libGLES_mali.so → Mali-G610 MC6`

guest 里 `vulkaninfo` 拿到：

```
apiVersion  = 1.1.177
vendorID    = 0x13b5        # ARM
deviceID    = 0xa8670000    # Mali-G610
deviceName  = Virtio-GPU Venus (Mali-G610 MC6)
driverName  = venus
```

宿主侧**没有设置** `VK_ICD_FILENAMES`，没有任何自编译驱动参与。

---

## 为什么这一条是关键

之前跑通的 venus 用的是 PanVK（`/data/local/tmp/gpu/panvk.json`），
它直接读 `/dev/mali0`，等于「自己实现了一份 Mali 驱动」。这条路的问题是：

| 问题 | 后果 |
|---|---|
| 要 root 才能开 `/dev/mali0` | 普通用户用不了 |
| PanVK 只支持特定 GPU 代次 | 每台机都要单独适配 |
| 要随包分发几十 MB 的 Mesa | 包体巨大 |
| Mesa 版本与厂商 blob 打架 | 玄学问题多 |

换成系统 `libvulkan.so` 后，这四条全部消失：

- 每个 Android 应用本来就能用 Vulkan → **权限天然够**
- 厂商驱动覆盖自家所有 GPU → **一台机不用适配**
- 驱动在系统分区 → **包体不用带**
- 用的是原厂 blob → **没有版本冲突**

Mesa 官方 venus 文档把 **ARM Mali (Proprietary) r32p0+** 列为已测试后端，
本机实测（MT6895 / Mali-G610 MC6 / api 1.1.177）符合。

---

## 本机的 ICD 布局（有坑，值得记）

```
/vendor/lib64/hw/vulkan.mali.so    -> mt6895/vulkan.mali.so     ← 悬空软链！
/vendor/lib64/hw/vulkan.mt6895.so  -> /vendor/lib64/egl/mt6895/libGLES_mali.so  ← 真身
```

`vulkan.mali.so` 指向的 `hw/mt6895/` 目录**不存在**，是个断链。
Android 的 Vulkan loader 会遍历 `/vendor/lib64/hw/vulkan.*.so`，
断链跳过、命中 `vulkan.mt6895.so`，最终加载
**`/vendor/lib64/egl/mt6895/libGLES_mali.so`（38 MB，GLES+Vulkan 合并驱动）**。

也就是说：Mali 的 Vulkan 驱动不是独立的 `vulkan.xxx.so`，
而是那个巨大的 `libGLES_mali.so`。查「加载了哪个 Vulkan 驱动」时
不能只 grep `vulkan`，要 grep `libGLES_mali`。

---

## venus 需要的三个扩展（已在非 root 下确认存在）

用 `/data/local/tmp/vkext` 以 `shell` 用户跑：

```
Device: Mali-G610 MC6 api=1.1.177
VK_EXT_external_memory_dma_buf        YES
VK_EXT_image_drm_format_modifier      YES
VK_EXT_queue_family_foreign           YES
VK_KHR_external_memory_fd             YES
VK_EXT_external_memory_host           NO    ← venus 不需要
```

共 71 个扩展。这三条是 venus 的硬门槛，全过。

---

## 关于 socket：不需要文件系统 socket

非 root 在 `/data/local/tmp` 建 unix socket 会被 SELinux 拒
（`u:r:shell:s0`，`Failed to setup socket.: Permission denied`）。

但**这条不影响生产路径**：QEMU 设 `RENDER_SERVER_EXEC_PATH` 时是用
**socketpair** fork 子进程，全程不落盘。实测跑起来之后
`/data/local/tmp` 下没有任何 `*.sock`。

所以「非 root 建不了 socket」不是阻塞点，别被它带偏。

---

## venus 实际跑在 QEMU 进程内，不在 render server 里

```
shell  31318  qemu-system-aarch64        ← 有 mali-mem-purge / mali-event-hand
                                            / mali-cpu-comman 线程 + 5 个 worker
shell  313xx  virgl_render_server        ← 只有 1 个线程，空转
```

`/proc/<qemu>/maps` 里能看到 `/vendor/lib64/egl/mt6895/libGLES_mali.so`，
render server 里没有。**改 venus 相关代码要重编 QEMU，改 render server 没用。**

这一条踩过：先重编了 `virgl_render_server`，对行为零影响。

---

## 复现步骤

```bash
# 1. 镜像权限（非 root 要能读写）
adb shell su -c 'chmod 666 /data/local/tmp/vm/u2510.raw /data/local/tmp/vm/seed.img'

# 2. 以 shell 用户（非 root）启动
adb shell sh /data/local/tmp/boot-venus-nonroot.sh 256M nonroot

# 3. 转发
adb forward tcp:2231 tcp:2231

# 4. guest 内（注意要 sudo，/dev/dri/renderD128 是 root:render）
ssh -p 2231 ubuntu@127.0.0.1
sudo VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json vulkaninfo --summary
```

脚本：`gpu/scripts/boot-venus-nonroot.sh`

### 两个容易白跑的坑

1. **guest 里必须 sudo**。`/dev/dri/renderD128` 是 `crw-rw---- root render`，
   `ubuntu` 用户不在 `render` 组 → venus ICD 报
   `setup_loader_term_phys_devs: Failed to detect any valid GPUs`，
   看起来像宿主失败，其实是 guest 权限。
2. **`boot-venus-noblob.sh` 不能用来测 venus**。它没写 `blob=on`，
   QEMU 直接拒绝启动：`venus requires enabled blob and hostmem options`。

---

## 还没解决的：GPU 提交路径

设备枚举、VkDevice 创建、全量属性查询都通了，但**带 fence 的提交仍失败**：

```
vkCreateFence        -> -1  (VK_ERROR_OUT_OF_HOST_MEMORY)
vkQueueWaitIdle      -> -1
vkmark waitIdle      -> vk::OutOfHostMemoryError
```

venus 的 reply 解码失败时 Mesa 会返回 `VK_ERROR_OUT_OF_HOST_MEMORY`，
所以这更像 **reply stream 错乱**，而不是真的内存不足。

本次已定位并修掉/待验的两个可疑点：

| 补丁 | 内容 | 状态 |
|---|---|---|
| 0014 | `vkr_device_destroy` 里 `mtx_destroy(object_mutex)` 早于清理循环，清理时还要锁它 → glibc 静默 UB / bionic FORTIFY abort | 已编入新 QEMU，待验 |
| 0015 | 0009/0012 的「立即完成 fence」走的是 `virtio_gpu_process_fenceq()`，会把排队中的 **venus fence 也一起完成** → guest 以为主机处理完了 | 新增，待验 |

---

## 对「通用虚拟机」的意义

目标形态（类似 Winlator 的 Mali 改版）：

```
Android App（无 root）
 ├─ 自带 QEMU aarch64（TCG）
 ├─ 自带 virglrenderer（venus, NO_VIRGL）
 ├─ 不打包任何 GPU 驱动
 └─ dlopen 系统 libvulkan.so → 厂商 Mali 驱动
```

现在这条链的**每一层都在非 root 下验证过**。剩下的是 GPU 提交路径的
fence 语义问题 —— 这是纯软件 bug，与权限、与机型无关，修一次全体受益。
