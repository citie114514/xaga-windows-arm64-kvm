# 🎯 venus + PanVK 打通了 —— 这是项目至今 venus 路线最好的状态

> 2026-12-10 22:00 实测

---

## 结果

guest 里：

```
$ sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json vulkaninfo --summary
GPU0:
	apiVersion         = 1.4.307
	deviceName         = Virtio-GPU Venus (Mali-G610 MC6)
	driverID           = DRIVER_ID_MESA_VENUS
```

宿主侧：

```
MESA: panvk: gpu_id 0xa8670000 variant 0 arch v10 model Mali-G610
vkr: ext mem dma_buf: features=0x6 exportFromImported=0x201 compatible=0x201 exportable=1
vkr: blob res=7 fd_type=2 res_fd=7 fcntl=1
vkr: blob res=8 fd_type=2 res_fd=7 fcntl=1
```

**关键对比**：

| | 厂商 Mali | PanVK |
|---|---|---|
| `features` | 0x4（只有 DEDICATED_ONLY） | **0x6** |
| `exportable` | **0** | **1** |
| apiVersion | 1.1.177 | **1.4.307** |

`exportable=1` 就是一切的关键 —— PanVK 能导出 dma_buf，所以 blob 能建起来、
fd 是有效的（`res_fd=7 fcntl=1`）。厂商驱动做不到，这就是之前所有失败的根。

---

## 打通它需要的四个修复（缺一不可）

### ① 让 render server 用上 PanVK（mount namespace + bind mount）

生产版 Android（`ro.debuggable=0`）的 libvulkan loader 忽略
`VK_ICD_FILENAMES` / `VK_DRIVER_FILES`，只按 `ro.hardware.vulkan=mali`
加载 `/vendor/lib64/hw/vulkan.mali.so`。

解法：`scripts/render-server-panvk.sh`

```sh
exec unshare -m /system/bin/sh -c '
    mount --bind /data/local/tmp/venus/panvk/libvulkan_panfrost.so \
                  /vendor/lib64/hw/vulkan.mali.so 2>/dev/null
    exec /data/local/tmp/venus/virgl_render_server "$@"
' sh "$@"
```

只影响 render server 这一个进程，进程退出后自动消失。

### ② guest 缺 `libvulkan_virtio.so`

ICD 清单 `/usr/share/vulkan/icd.d/virtio_icd.json` 指向
`libvulkan_virtio.so`，但镜像里**根本没装这个库**：

```
MESA-VIRTIO: debug: failed to open /dev/dri/renderD128   ← 先是这个
```

装 `mesa-vulkan-drivers` 解决：

```sh
sudo apt-get install -y mesa-vulkan-drivers
```

### ③ guest 用户没有 render 组权限

```
MESA-VIRTIO: debug: failed to open /dev/dri/renderD128
```

`/dev/dri/renderD128` 是 `crw-rw---- root:render`，而 `ubuntu` 用户
不在 `render` 组（`id | grep -c render` → 0）。

用 `sudo` 跑即可（或 `usermod -aG render ubuntu`）。

### ④ 别忘了 `VK_ICD_FILENAMES`

guest 里要显式指定 venus ICD（否则只看到 llvmpipe）：

```sh
export VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json
```

---

## 现在的状态：枚举通过，提交还差最后一步

`vkmark` 跑起来后：

```
MESA-VIRTIO: debug: stuck in ring seqno wait with iter at 4096
MESA-VIRTIO: debug: aborting on ring fatal error at iter 4096
```

宿主侧对应：

```
vkr: failed to import resource: invalid res_id 9
vkr: vkAllocateMemory resulted in CS error
vkr: ring_submit_cmd: vn_dispatch_command failed
```

**新的失败点比之前小得多**：res 7/8 都成功建了 blob，到 res 9 时
宿主说「没有这个 res_id」。也就是 guest 引用了一个宿主没建成的资源。

下一步：在 `vkr_context_create_resource` / `vkr_context_import_resource`
里打印 res_id 和结果，找出 res 9 为什么没建成。

---

## 与之前所有失败的关系

之前十几轮一直在用**厂商 Mali** 当 venus 后端，而它 `exportable=0`，
所以无论怎么改都走不通 —— 那些失败（`vkMapMemory -5`、
`RESOURCE_CREATE_BLOB UNSPEC`、`vkCreateFence OOM`）都是同一个根因的不同表现。

换成 PanVK 之后，这条根因消失了。剩下的 `invalid res_id 9` 是**另一类问题**，
范围小得多。

---

## 工具

- `gpu/releases/vkprobe.c` + `scripts/mkvkprobe.sh` ——
  最小 Vulkan 枚举器，能直接判定「当前进程实际加载的是哪个 Vulkan 驱动」
- `gpu/scripts/render-server-panvk.sh` —— PanVK 包装脚本
- `gpu/scripts/boot-venus-panvk.sh` —— venus + PanVK 启动脚本

---

## 追到最后一环：资源表是 per-context 的

加日志（0039）后拿到精确序列：

```
vkr: create_resource res=3 blob_id=0 size=135168  flags=0x1 -> ok=1 type=2 fd=6
vkr: create_resource res=4 blob_id=0 size=1048576 flags=0x1 -> ok=1 type=2 fd=6
vkr: create_resource res=5 blob_id=0 size=135168  flags=0x1 -> ok=1 type=2 fd=7
vkr: create_resource res=6 blob_id=0 size=1048576 flags=0x1 -> ok=1 type=2 fd=7
vkr: failed to import resource: invalid res_id 7
vkr: vkAllocateMemory resulted in CS error
```

（`type=2` = `VIRGL_RESOURCE_FD_SHM`，`flags=0x1` = USE_MAPPABLE，
说明这几个都是 venus 内部的 SHM 环形缓冲，不是 blob。）

### 关键观察

- res 3/4 建在**一个上下文**，res 5/6 建在**另一个上下文**（fd 从 6 变 7）
- 导入失败的是 **res 7** —— 从来没被创建过
- `vkr_context_get_resource(ctx, res_id)` 查的是**当前 venus 上下文**的资源表

所以最可能的原因是：**guest 在某个上下文里 import 一个在另一个上下文
（或根本没建）的资源**。venus 的资源表是 per-`vkr_context` 的，
跨上下文不可见。

### 下一步（很具体）

1. 在 `vkr_context_import_resource` 和 `vkr_get_fd_info_from_resource_info`
   里把 **ctx_id** 也打出来，确认 res 7 该属于哪个上下文
2. 在 `vkr_renderer_create_resource` 里打 ctx_id，和上面的对照
3. 如果确认是跨上下文，就要看 venus 的 `VkImportMemoryResourceInfoMESA`
   语义是不是本来就该支持跨上下文（或 QEMU 侧创建资源时用错了 ctx）

### 当前整体状态（这是重点）

```
✅ venus 枚举：Virtio-GPU Venus (Mali-G610 MC6)，api 1.4.307
✅ 宿主驱动：PanVK，exportable=1，能导出 dma_buf
✅ blob/SHM 资源能正常创建，fd 有效
✅ 之前的 vkMapMemory -5 / RESOURCE_CREATE_BLOB UNSPEC / vkCreateFence OOM 全部消失
❌ vkmark 跑到资源导入时失败（跨上下文资源表）
```

**从「完全打不通」到「只差资源表这一环」** —— 这是实质性的推进。

---

## 更正：不是跨上下文，是 res 7 压根没被创建

加上 ctx_id 之后拿到决定性数据：

```
create_resource ctx=2 res=3 size=135168  -> ok=1 type=2 fd=6
create_resource ctx=2 res=4 size=1048576 -> ok=1 type=2 fd=6
create_resource ctx=3 res=5 size=135168  -> ok=1 type=2 fd=7
create_resource ctx=3 res=6 size=1048576 -> ok=1 type=2 fd=7
failed to import resource: ctx=3 invalid res_id 7
```

**创建和导入都在 ctx=3**，所以不是跨上下文问题。

真正的事实是：**res 7 从来没有被创建过** —— 日志里没有
`create_resource ctx=3 res=7` 这一行。

### 意味着什么

guest 在 ctx=3 里建了 res 5/6（SHM 环形缓冲），然后
`vkAllocateMemory` 时带着 `VkImportMemoryResourceInfoMESA{resourceId=7}`
来导入 res 7 —— 但这个资源本该由 guest 先通过 DRM 接口
（`DRM_IOCTL_VIRTGPU_RESOURCE_CREATE_BLOB`）创建，QEMU 再调
`virgl_renderer_resource_create_blob` 转到宿主。

**这一步没发生。** 可能：

1. guest 的 Mesa 走了 `VIRTGPU_CCMD_PIPE_RESOURCE_CREATE`（CS 命令）而不是
   DRM ioctl，而宿主没处理这条命令
2. QEMU 侧的 blob 创建路径没把请求转下来
3. guest 的 venus 认为 `supports_blob_id_0` 就不用建资源，但宿主不认

### 下一步

在 QEMU 的 `virtio_gpu_virgl_resource_create_blob` 里加日志，
看 guest 到底有没有发 `RESOURCE_CREATE_BLOB` 命令下来。
如果没发 → 是 guest Mesa 的行为；如果发了但宿主没建 → 是 QEMU/virglrenderer 的转发问题。

### 这一轮的整体推进

```
之前：完全打不通（厂商 Mali exportable=0，blob 永远建不起来）
现在：venus 枚举通过 (api 1.4.307)、PanVK 正常、SHM 资源能建、
      只差「blob 资源创建请求没到宿主」这一环
```

---

## 决定性结果：guest 从来没发过 RESOURCE_CREATE_BLOB

给 QEMU 的 `virgl_cmd_resource_create_blob()` 加了入口日志（`scripts/patch-qemu-blob-log.py`），
跑一次 vkmark 后：

```
总数: 0
```

**guest 一次都没发过 blob 创建命令。**

这直接排除了「QEMU 没把请求转下来」这个可能 —— 请求压根没到 QEMU。

### 说明什么

guest 的 Mesa（25.2.8）在这个配置下**不走 DRM blob 路径**。
它建了 SHM 环形缓冲（res 5/6，走普通 `RESOURCE_CREATE`），
然后 `vkAllocateMemory` 时直接带着
`VkImportMemoryResourceInfoMESA{resourceId=7}` 来导入一个**宿主从未创建**的资源。

也就是说 guest 认为 res 7 应该已经存在 —— 它期待宿主（或它自己通过某条 CS 命令）
先把这个资源建好，但那条路径没跑通。

### 排查范围从三个缩到一个

之前列了三种可能：

| 可能 | 状态 |
|---|---|
| QEMU 没把 blob 创建请求转下来 | ❌ **排除**（QEMU 一次都没收到） |
| guest Mesa 走了 CS 命令而不是 DRM ioctl | ⬅️ **只剩这个** |
| guest 认为 supports_blob_id_0 就不用建资源 | ⬅️ 也归到这里 |

下一步应该在 venus 的 CS 命令分发里找：guest 发 `vkAllocateMemory` 之前，
有没有发过 `VIRTGPU_CCMD_PIPE_RESOURCE_CREATE` 之类的命令，
宿主有没有正确处理。入口在 `vkr_dispatch_vkAllocateMemory` 之前的
`vn_dispatch_command`。

### 这一轮的净收益

一个**决定性的否定结果**：QEMU 侧完全无辜。这比继续在 QEMU 里加日志有价值得多。

---

## `VN_PERF=no_fence_feedback` 是必需的（文档里记过，这次验证了）

不设它时：

```
MESA-VIRTIO: debug: stuck in ring seqno wait with iter at 4096
MESA-VIRTIO: debug: aborting on ring fatal error at iter 4096
```

设了之后 vkmark **越过了枚举、进入实际 benchmark**：

```
    Device ID:      0xA8670000
    Device Name:    Virtio-GPU Venus (Mali-G610 MC6)
    Driver Version: 104865800
    Device UUID:    fd8a39def40cf18fceef182f7211ad1e
=======================================================
[vertex] device-local=true:
```

**这是本项目第一次跑到「真正开始画东西」这一步。**

## 但第一个 benchmark 就撞上资源问题

```
[vertex] device-local=true:MESA-VIRTIO: debug: vn_ring_submit abort on fatal
```

宿主侧：

```
create_resource ctx=3 res=13 blob_id=0 size=135168  -> ok=1 type=2 fd=7
create_resource ctx=3 res=14 blob_id=0 size=1048576 -> ok=1 type=2 fd=7
vkr: ext mem dma_buf: features=0x6 exportable=1
vkr: failed to import resource: ctx=3 invalid res_id 15
vkr: vkAllocateMemory resulted in CS error
```

res 13/14 是 venus 的环形缓冲（SHM）。真正要用的 res 15 没被创建。

## vkcube 的情况

```
Selected WSI platform: xlib
Environment variable DISPLAY requires a valid value.
```

vkcube 需要窗口系统，而且**没有 headless WSI**（`--wsi headless` 不支持）。
要跑它得先在这个 guest 里装 Xorg/Xvfb —— 那是另一件事。

vkmark 走 KMS/DRM 不需要显示，所以后续测试以 vkmark 为主。

## 当前状态总结

| 项 | 状态 |
|---|---|
| venus 枚举 | ✅ Virtio-GPU Venus (Mali-G610 MC6)，api 1.4.307 |
| 宿主驱动 | ✅ PanVK，exportable=1 |
| 进入 benchmark | ✅ 需要 `VN_PERF=no_fence_feedback` |
| 实际渲染 | ❌ 第一个 benchmark 就撞 `invalid res_id 15` |
| vkcube | ⏸ 需要窗口系统，guest 里没装 |

**失败点已经从「完全打不通」推进到「第一条 draw 之前的资源分配」。**

---

## QEMU 两条资源创建路径都是 0 次调用

给 `virgl_cmd_create_resource_3d` 和 `virgl_cmd_resource_create_blob`
都加了 `fprintf(stderr, ...)` 入口日志，确认补丁在二进制里：

```
$ strings qemu-system-aarch64 | grep -c "RESOURCE_CREATE_3D"   -> 1
$ strings qemu-system-aarch64 | grep -c "RESOURCE_CREATE_BLOB" -> 1
```

跑完 vkmark 之后：

```
$ grep -c "QEMU:" kvm-panvk.log
0
```

**两条路径都是零次调用。**

### 这说明什么

render server 里明明看到 `create_resource res=11/12/13/14`，
但 QEMU 的两个资源创建函数都没被调用 —— 所以那些资源**不是 guest 通过
DRM 命令创建的**，而是 virglrenderer 在**创建 venus 上下文时内部创建的**
（venus 的环形缓冲就是两块 SHM：135168 = 命令环，1048576 = 大缓冲）。

也就是说：

- venus 环形缓冲：宿主内部创建，正常工作
- guest 真正要用的显存资源（res 15）：**guest 从来没请求 QEMU 创建**

### 结论

guest 的 Mesa 25.2.8 在这个配置下，`vkAllocateMemory` 时直接引用
`resourceId=15`，但**既不通过 DRM ioctl 创建，也不通过 CS 命令创建**。
它期待这个资源已经存在。

这已经超出「接线问题」的范围，是 **guest Mesa 与宿主 virglrenderer 的
协议行为不一致**。下一步要么：
1. 换一个与 virglrenderer 1.3.0 匹配的 guest Mesa 版本
2. 或者升级宿主 virglrenderer 到与 Mesa 25.2.8 匹配的版本
3. 或者查 Mesa 的 venus 在什么条件下才会走 DRM blob 路径
   （可能与 `vn_renderer_info::has_blob_id_0` / `VIRTGPU_PARAM_3D_FEATURES` 有关）

### 这一轮的净收益

- ✅ 确认 `VN_PERF=no_fence_feedback` 必需，加上它 vkmark 能进入 benchmark
- ✅ 排除 QEMU 侧两个资源创建路径（都是 0 次调用）
- ✅ 查明 res 11–14 是 venus 环形缓冲（宿主内部创建），不是 guest 请求的
- ❌ 仍未跑出 vkmark 分数

---

## 边界收窄：venus 的「查询」全好，只有「设备内存分配」坏

`vulkaninfo` 完整输出（不是 `--summary`）能跑通：

```
deviceName        = Virtio-GPU Venus (Mali-G610 MC6)
maxMemoryAllocationCount = 4294967295
bufferImageGranularity   = 0x00000040
deviceName        = Mali-G610 MC6          <- 宿主侧 PanVK 的回报
```

它创建设备、查询 properties / memory properties / 扩展列表，全部正常。

**所以 venus 的环形通信、命令编解码、设备创建都是好的。**
唯一坏的是：`vkAllocateMemory` 要走设备内存时，guest 引用一个宿主从不创建的资源。

## 尝试记录（QEMU 命令日志没抓到，原因待查）

给 `virtio_gpu_virgl_process_cmd` 顶部加了命令日志，确认：

- 补丁在二进制里（`strings | grep -c QEMUCMD` = 1）
- 部署的二进制 md5 与本地一致（`aa021562...`）
- 但日志里 **0 条 QEMUCMD，也 0 条 "ctrl 0x"**

而 EDK2 固件侧的 `VirtioGpuSendCommandWithReply: Request=0x103 Response=0x1203`
是有的 —— 说明命令确实到了 QEMU 并被回复了，只是没走我加日志的那个函数入口
（或走了但被 `VIRTIO_GPU_FILL_CMD` 提前 return 掉了）。

**这一条没查清，不写结论。**

## 诚实的进度评估

| 阶段 | 状态 |
|---|---|
| venus 枚举 | ✅ |
| venus 设备创建 / 属性查询 | ✅ |
| venus 环形通信 | ✅ |
| venus 设备内存分配 | ❌ guest 引用从不创建的资源 |
| 定位到具体代码行 | ⏸ QEMU 命令日志没抓到，需换方法 |

**这不是「差一个 bug」的距离了，是版本兼容问题。**
guest 是 Mesa 25.2.8，宿主是 virglrenderer 1.3.0。两边对「谁来创建资源」
的理解不一致。要解决得对齐版本 —— 要么换 guest Mesa，要么升级宿主
virglrenderer，两者都是重编一大坨东西。

## 与此同时，GL 路线是好的

`FINDING-virgl-vrend-works.md` 里那条路（vrend + Mali GLES）：
glmark2 412 分、A/B 对照快 25–100 倍、neverball 渲染正常、有可视桌面。
**那条路随时能交付。**

---

## 我一直在 grep 错的文件（诊断失误）

前面几轮反复报告「QEMU 日志 0 条」——**原因是我看错了文件**。

`boot-venus-panvk.sh` 里：

```sh
-serial file:$LOG \        # $LOG = kvm-panvk.log  <- 串口输出
...</dev/null >$V/qkvm.log 2>&1 &   # QEMU 的 stdout/stderr 在 qkvm.log
```

我的 `fprintf(stderr, ...)` 全都写进了 **`qkvm.log`**，而我一直在 grep
`kvm-panvk.log`。换成正确文件后：

```
$ grep -c QEMUENTER qkvm.log   ->  847
$ grep -c QEMUCMD   qkvm.log   ->  847
```

**847 条全在。** 白白浪费了几轮。

## 拿到真实的命令清单（847 条）

```
446  type=0x105   TRANSFER_TO_HOST_2D
446  type=0x104   RESOURCE_FLUSH
  6  type=0x103   SET_SCANOUT
  4  type=0x106   RESOURCE_ATTACH_BACKING
  4  type=0x101   RESOURCE_CREATE_2D
  4  type=0x100   GET_DISPLAY_INFO
  3  type=0x107   RESOURCE_DETACH_BACKING
  3  type=0x102   RESOURCE_UNREF
  1  type=0x203   CTX_DETACH_RESOURCE
  1  type=0x10a   RESOURCE_ASSIGN_UUID
  1  type=0x108   GET_CAPSET_INFO
```

关键缺席：

- **`GET_CAPSET` (0x109) 0 次** —— guest 从来没取过 venus capset
- **`RESOURCE_CREATE_BLOB` (0x10b) 0 次** —— 从来没建过 blob 资源
- `CTX_CREATE` (0x200) 也没有

也就是说 guest 的 venus 完全靠环形缓冲通信，**从不使用 virtio-gpu 的
blob 资源协议** —— 那它引用的 res 7 自然永远不存在。

## 试过的开关：`supports_blob_id_0 = false`

加了 `VKR_NO_BLOB_ID_0` 开关重测：

- `SUBMIT_3D` (0x207) 从 0 次变成 **12 次** —— guest 的行为确实变了
- 但 `RESOURCE_CREATE_BLOB` **仍然是 0 次**
- 结果不变：`invalid res_id 7` / `vkAllocateMemory CS error`

**所以这不是 `supports_blob_id_0` 的问题。**

## 结论

guest 的 Mesa 25.2.8 在这个宿主配置下，**不会**通过 DRM 创建 blob 资源，
而它的 venus 又期待这些资源存在。这是 guest 驱动与宿主 virglrenderer
对协议理解的不一致，不是靠某个开关能调过来的。

要真正解决，需要在 Mesa 侧或 virglrenderer 侧改代码 —— 属于版本/实现对齐，
工作量远大于前面那些「找到 bug 修掉」。
