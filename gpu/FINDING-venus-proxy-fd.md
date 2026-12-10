# venus 映射失败的完整因果链（2026-12-10 晚）

> 设备：xagapro / MT6895 / Mali-G610 MC6，KVM 启动 7 秒。
> 结论：**不是 fence 的问题，也不是 Mali 不能导出，而是 per-context proxy socket 变坏。**

---

## 一句话因果链

```
proxy socket 变坏 (EBADF)
  → blob 创建失败（guest 内核报 0x1200 UNSPEC, command 0x010c）
    → 资源没有宿主后端
      → vkMapMemory 返回 -5 (VK_ERROR_MAP_FAILED)
        → vkCreateFence / vkQueueWaitIdle 返回 -1 (OOM)
```

每一环都有实测证据，见下。

---

## 证据 1：`vkMapMemory` 精确失败在 -5

`maptest`（`gpu/releases/maptest.c`）只做「分配 → 绑定 → 映射」：

```
vkAllocateMemory(dev, &mai, ...)          -> 0
vkMapMemory(dev, mem, 0, WHOLE, 0, &ptr)  -> -5  <<< FAIL
vkCreateBuffer(...)                        -> 0
vkBindBufferMemory(...)                    -> 0
vkMapMemory(dev, mem2, 0, WHOLE, 0, &ptr2)-> -5  <<< FAIL
```

**分配和绑定都成功，只有映射失败。** 所以不是内存不够，是这块内存没有可映射的宿主后端。

---

## 证据 2：guest 内核说 blob 创建失败

```
[drm:virtio_gpu_dequeue_ctrl_func] *ERROR* response 0x1200 (command 0x10c)
```

- `0x010c` = `VIRTIO_GPU_CMD_RESOURCE_CREATE_BLOB`
- `0x1200` = `VIRTIO_GPU_RESP_ERR_UNSPEC`

QEMU 在 `virgl_renderer_resource_create_blob()` 返回 false 时就回 UNSPEC。
所以 **blob 在宿主侧就没建起来**，guest 自然映射不了。

---

## 证据 3：宿主侧 blob 创建撞上 EBADF

```
D virgl_render_server: failed to send message: Bad file descriptor
D virgl_render_server: failed to dispatch context op 2
```

blob 创建走的是 `proxy_context_get_blob()` → `proxy_socket_send_request(&ctx->socket, ...)`。
`EBADF` 意味着 `ctx->socket.fd` 这个 fd 在进程里**已经不是打开状态**。

---

## 证据 4：这个 fd 在创建时是好的

`proxy_client_create_context()` 收到 fd 后做了校验：

```c
if (!proxy_socket_is_seqpacket(ctx_fd)) { close(ctx_fd); return false; }
```

校验不过就会 `failed to create a context` 并放弃。我们没看到这条日志，
说明 **ctx_fd 在 context 创建时是合法的 SOCK_SEQPACKET**，
是之后被某处 `close()` 掉的。

所以这是一个 **fd 生命周期 bug（双关/误关）**，不是权限、不是设备、不是 Mali 的问题。

---

## 证据 5：Mali 确实不能导出 dma_buf（推翻了方案 B）

用 0020 补丁打印 `vkGetPhysicalDeviceExternalBufferProperties` 的真实位：

```
vkr: ext mem dma_buf: features=0x4 exportFromImported=0x0 compatible=0x200 exportable=0
```

解码：

| 字段 | 值 | 含义 |
|---|---|---|
| `features` | `0x4` | 只有 `VK_EXTERNAL_MEMORY_FEATURE_DEDICATED_ONLY_BIT`，**没有 EXPORTABLE_BIT(0x1)** |
| `exportFromImportedHandleTypes` | `0x0` | 不支持把导入的 handle 再导出 |
| `compatibleHandleTypes` | `0x200` | `VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT` |

**Mali 专有驱动只支持「导入」dma_buf，不支持「导出」。**

所以 `VKR_FORCE_DMA_BUF_EXPORT=1`（0020）这条路前提就不成立 ——
强制置真只会让 venus 去做一件驱动做不到的事。已从启动脚本里撤掉。

这也解释了为什么上游 virglrenderer 在 Android 上必须走
AHB（`AHardwareBuffer` 外部分配 + 导入）那条路（补丁 0001）：
因为厂商驱动不给你导出。

---

## 当前运行配置

`gpu/scripts/boot-venus-kvm.sh`：

```sh
export VKR_ALLOW_ZERO_SIZE_FD=1   # AHB 的 fd 不支持 lseek
# export VKR_NO_AHB=1             # 方案B，因 Mali 不能导出 dma_buf 而放弃
# export VKR_FORCE_DMA_BUF_EXPORT=1
```

`hostmem=256M`，`venus=on,blob=on`，KVM。

---

## 下一步该查什么

### 首选：找那个 double close

`ctx->socket.fd` 被谁关了。嫌疑集中在：

1. `vkr_device_memory_export_blob()` 里的 `close(fd)` 失败分支
   —— 如果 `fd` 恰好等于 ctx socket 的编号，就会误关
2. `vkr_ahb_alloc()` 返回的 fd 由调用方 `close()` 的路径
   （`vkr_dispatch_vkAllocateMemory` 的 `local_import_info.fd` 清理）
3. `proxy_socket_receive_reply_with_fds()` 收到多余 fd 时的关闭逻辑

最快的验证手段：在 `proxy_socket_init()` 里记下 fd，在
`proxy_socket_fini()` 里打日志，再在每次 `close()` 前后对比
`/proc/self/fd` —— 或者直接用 `strace -f -e trace=close,dup` 抓一遍。

### 次选：升 virglrenderer

当前是 **1.3.0**（tarball，无 git 历史）。上游更新的版本里
proxy 层有过改动，值得试 1.4.x 看是否已修。

### 备选：绕开 proxy

`VIRGL_RENDERER_RENDER_SERVER` 让 virglrenderer 起了 proxy 层。
如果能让 venus 直接在 QEMU 进程里跑（不经过 proxy socket），
这条 bug 就绕过去了 —— 但需要改 `virglrenderer.c` 的初始化路径，
让 venus 在没有 RENDER_SERVER 时也能初始化。

---

## 已确认可用的基线（没被破坏）

- KVM 启动 **7 秒**（`-accel kvm -cpu host`，补丁 0013）
- guest 里 `vulkaninfo` → `Virtio-GPU Venus (Mali-G610 MC6)`，`vendorID=0x13b5`
- 非 root 路线成立（系统自带 Mali Vulkan 驱动，不设 `VK_ICD_FILENAMES`）

---

## 重要修正（同日稍晚）：坏的不是 proxy socket

0021 的 dup 补丁编完发现二进制 md5 没变，进一步查证：

- `proxy_socket.c` **根本没有编进 `build-android-static`**（找不到 `proxy_socket.c.o`）
- 二进制里 `strings` 搜不到 0021 加的那句日志

也就是说：那句 `failed to send message: Bad file descriptor` **不是** proxy 打的，
而是 **`server/render_socket.c:205`** 的 `render_log()` 打的
（两处文案一模一样，之前认错了）。

所以真正坏掉的是 **render server 与 QEMU 之间的 per-context socket**
（`ctx->socket.fd`，由 QEMU 通过 SCM_RIGHTS 传过来的那个），
不是 virglrenderer 内部 proxy 层的 socket。

`failed to dispatch context op N` 来自 `server/render_context.c` 的 fail 分支。

### 顺带发现的一个真实缺陷

`render_context_dispatch_create_resource()`：

```c
if (!ok)
   return render_socket_send_reply(&ctx->socket, &reply, sizeof(reply));
```

资源创建失败时回的是一个 **不带 fd 的 reply**。对应到 QEMU 侧
`proxy_context_get_blob()` 就是 `reply_fd_count == 0`
→ 打出 `invalid reply for blob N` —— 这正是最早看到的那条日志。
所以 `invalid reply for blob` 是**结果**，不是原因。

### 修正后的下一步

在 `render_socket_init()` / `render_socket_fini()` 里打印 fd 编号，
并在 `render_context_destroy` 前后对比 `/proc/self/fd`，确认这个
QEMU 传来的 per-context fd 是被谁关掉的（嫌疑：context 创建失败后
`fail:` 分支的 `close(req_fds[i])` 与 dispatch 内部的 close 重复）。

---

## 最终定位（19:35）：DMABUF blob 的 res_fd 是 0

加了两处日志后拿到决定性数据：

```
render socket fd 35 -> dup 64
render socket fd 3  -> dup 65
blob res=3 fd_type=2 res_fd=6 fcntl=1     ← SHM，fd 6 有效
blob res=4 fd_type=2 res_fd=6 fcntl=1     ← SHM，fd 6 有效
blob res=5 fd_type=0 res_fd=0 fcntl=0     ← DMABUF，res_fd=0
blob res=6 fd_type=0 res_fd=0 fcntl=-1    ← DMABUF，res_fd=0 且 fd 0 已关闭
failed to send message: Bad file descriptor (fd=65 fcntl=1)
```

### 先纠正一个判读错误

`enum virgl_resource_fd_type` 的真实定义（`src/virgl_resource.h:35`）是：

```c
enum virgl_resource_fd_type {
   VIRGL_RESOURCE_FD_DMABUF,          /* = 0 */
   VIRGL_RESOURCE_FD_OPAQUE,          /* = 1 */
   VIRGL_RESOURCE_FD_SHM,             /* = 2 */
   VIRGL_RESOURCE_OPAQUE_HANDLE,      /* = 3 */
   VIRGL_RESOURCE_FD_INVALID = -1,
};
```

所以 `fd_type=0` 是 **DMABUF**，不是 INVALID。之前按「0=INVALID」判读是错的。

### 真正的 bug

**DMABUF 类型的 blob，`blob.u.fd` 出来是 0。**

而 `render_context_dispatch_create_resource()` 无条件把这个 fd 塞进 SCM_RIGHTS：

```c
render_socket_send_reply_with_fds(&ctx->socket, &reply, sizeof(reply), &res_fd, 1);
```

于是 `sendmsg` 试图传 fd 0：
- res=5 时进程里 fd 0 还开着（fcntl=0）→ 把 **stdin** 当 blob fd 传了出去
- res=6 时 fd 0 已关闭（fcntl=-1）→ `sendmsg` 返回 **EBADF**，整条 reply 丢失

reply 丢了 → QEMU 侧 `proxy_context_get_blob()` 失败 → 宿主回
`VIRTIO_GPU_RESP_ERR_UNSPEC` → guest 内核报 `RESOURCE_CREATE_BLOB` 失败
→ 资源没有宿主后端 → `vkMapMemory` 返回 `-5`。

**整条因果链闭合，源头就是「DMABUF blob 的 fd 是 0」。**

### 为什么 DMABUF blob 的 fd 会是 0

`vkr_renderer_create_resource()` 里是 `*out_res_fd = blob.u.fd;`，
所以问题出在 `vkr_device_memory_export_blob()` 产出的 `blob.u.fd`。

注意：`struct virgl_context_blob blob;` 在
`vkr_context_create_resource_from_device_memory()` 里是**栈上未初始化**的，
只在函数末尾 `*out_blob = blob;`。如果某条路径提前 return true 而没写
`blob.u.fd`，就会拿到垃圾值 —— 这里恰好是 0。

而且 `vkr_renderer_create_resource()` 里原本有一句

```c
assert(blob.type == VIRGL_RESOURCE_FD_SHM || blob.type == VIRGL_RESOURCE_FD_DMABUF ||
       blob.type == VIRGL_RESOURCE_FD_OPAQUE);
```

**release 构建被 NDEBUG 去掉**，所以这个校验从来没生效过（0024 已把它换成硬检查）。

### 下一步（明确）

1. 在 `vkr_device_memory_export_blob()` 里打印每条分支最终设置的
   `blob->type` / `blob->u.fd`，找出 DMABUF 分支为什么没写 fd
   （重点看 `mem->might_export` 为假时走的路径）
2. 在 `render_context_dispatch_create_resource()` 里，`res_fd <= 0` 时
   **不要**走 `send_reply_with_fds`，改成 `send_reply`（不带 fd），
   这样至少不会把 stdin 传出去、也不会 EBADF
3. 给 `struct virgl_context_blob blob` 加 `= {0}` 初始化，避免未初始化值

---

## 0025 的效果（19:39 实测）：EBADF 消除，暴露出下一层

```
blob res=3 fd_type=2 res_fd=6 fcntl=1
blob res=4 fd_type=2 res_fd=6 fcntl=1
blob res=5 fd_type=0 res_fd=0 fcntl=0
blob res=5 low fd -> dup 66          ← 低 fd 号 dup 到高位后正常发送
blob res=6 fd_type=0 res_fd=0 fcntl=-1
blob res=6 has no valid fd (0), reply without fd   ← 干净失败，不再 EBADF
```

- ✅ `failed to send message: Bad file descriptor` **完全消失**
- ✅ 不会再出现「把 stdin 当 blob fd 传出去」
- ❌ `vkMapMemory` 仍然是 -5

所以 **EBADF 只是把错误放大了一层的放大器，不是最底层**。
底下还有一层：**DMABUF blob 导出的 fd 本身拿不到有效值**。

### 新的可疑点：render server 的 stdin 是关的

日志里 `res_fd=0 fcntl=0` 说明 `vkGetMemoryFdKHR()` 返回了 **fd 0** ——
这是内核分配「最小空闲 fd」的结果，意味着 **render server 进程的
stdin 已经被关掉了**。

这就带来两个后果：
1. blob 的 fd 会落在 0/1/2 这种特殊编号上，容易和 stdio 混淆
2. fd 0 在「导出」和「发送」之间可能又被关闭，于是出现 `fcntl=-1`

### 下一步（两条，都很具体）

1. **在 render server 启动时保证 0/1/2 是打开的**
   （`open("/dev/null")` 补齐到 3 个 fd），这样 blob fd 至少从 3 开始，
   不会撞 stdio。这是最小改动、最可能直接见效的一条。
2. 在 `vkr_device_memory_export_blob()` 的 DMABUF 分支里，打印
   `vkGetMemoryFdKHR` 返回的 fd 和 `fcntl` 结果，确认 res=6 那次
   到底是「返回 0 但随后被关」还是「根本没走到 GetMemoryFdKHR」。

---

## 0026 的否定结果（19:40）：OPAQUE 需要 minigbm，当前构建没开

按「走 OPAQUE + hostmem 窗口」的思路加了 0026（AHB 按 OPAQUE_FD 导入 +
让 OPAQUE 出现在 valid_fd_types），配合 `VKR_PREFER_OPAQUE=1` 实测：

```
vkr: minigbm_allocation is not enabled
vkr: failed to look up object 8 of type 8
vkr: vkBindBufferMemory2 resulted in CS error
vkr: ring_submit_cmd: vn_dispatch_command failed
vkr: submit_cmd: early bail due to fatal decoder state
```

context 直接变 fatal，比原来更糟。原因很清楚：

**OPAQUE 那条路在 virglrenderer 里要求 `ENABLE_GBM_ALLOCATION`
（meson `-Dminigbm_allocation=true`）**，而我们的构建是关的
（Android 上没有 gbm，当初正是因为这个才写了 0001 的 AHB 分配器）。

所以三条路各自的真实约束是：

| 路径 | 前提 | 在 xaga 上的状态 |
|---|---|---|
| DMABUF 导出 | 厂商驱动要能导出 dma_buf | ❌ Mali `features=0x4`，不能导出 |
| OPAQUE 导出 | 要 `minigbm_allocation=true` | ❌ 当前构建没开 |
| AHB 外部分配（0001） | 只能配 DMABUF 导出 | ⚠️ fd 能发出去，但 guest mmap 不了 |

### 结论：要么开 minigbm，要么自己实现 OPAQUE 的映射

最直接的下一步是 **把 virglrenderer 用 `-Dminigbm_allocation=true` 重编**，
并给 Android 提供 minigbm（`libminigbm` 或 gralloc 的 gbm 实现）。
这样 OPAQUE 路径才能真正跑起来，blob 通过 hostmem PCI 窗口映射，
不依赖 fd 能不能 mmap —— 这正是 Android 上 venus 的设计路径。

（旁注：`VKR_RENDER_SOCKET_DUP=1` 目前还开着，它本身没坏处，
但既然 EBADF 已由 0025 从根上消除，可以关掉以贴近上游行为。）

---

## 0027 的效果（19:47）：OPAQUE 打通了，但撞上 CS 解码错误

补上 `vkr_ahb_get_fd()`（从 AHardwareBuffer 的 native_handle 里 dup fd）
之后，OPAQUE 路径终于能被选中：

```
vkr: AHB: mark OPAQUE valid (valid_fd_types=0x3)      ← 0026 生效
vkr: AHB allocated 4096 bytes, fd=13, type=1          ← type=1 = OPAQUE_FD
vkr: vkBindBufferMemory2 resulted in CS error         ← 新错误
vkr: submit_cmd: early bail due to fatal decoder state
```

（`minigbm_allocation is not enabled` 还会出现，但那是
`vkr_gbm_bo_destroy()` 桩打的，无害。）

### 现在的卡点变了

不再是「blob 拿不到 fd」，而是 **venus 的命令流解码出错**：

```
vkr: failed to look up object 8 of type 8
vkr: vkBindBufferMemory2 resulted in CS error
vkr: submit_cmd: early bail due to fatal decoder state
```

意思是 guest 发来的 `vkBindBufferMemory2` 里引用了一个宿主对象表里
**不存在的对象 id**。这通常意味着前面某个创建对象的命令失败了，
guest 和宿主的对象表就此错位。

所以下一步要看的是：在 `vkBindBufferMemory2` 之前，
**哪个对象的创建失败了**。做法是在 `vkr_context_alloc_object()`
失败时把 `id` 和 `type` 打出来（现在只在 id 为 0 或重复时才打）。

### 已确认的进展（相对本轮开始时）

| 项 | 之前 | 现在 |
|---|---|---|
| blob 的 fd 能传出去 | ❌ EBADF，reply 整条丢失 | ✅ 0025 修好 |
| OPAQUE 类型能被选中 | ❌ valid_fd_types 只有 DMABUF | ✅ 0026 + 0027 |
| 失败表现 | 静默 UNSPEC | ✅ 明确报出 CS error 和对象 id |

失败点从「完全不知道发生了什么」推进到了「知道是对象表错位」。

---

## 0033–0037：把 AHB 这条路探到底了（结论：gralloc 缓冲 Mali 不收）

这一轮连续修掉了 AHB 分配器的三个真 bug，`AHardwareBuffer_allocate`
终于能成功，但 **Mali 仍然拒绝把它导入成 Vulkan 内存**。

### 修掉的真 bug

| 补丁 | 问题 | 现象 |
|---|---|---|
| 0033 | `width = size` 配 RGBA8888（每像素 4 字节），实际 buffer 是 `size*4` | 尺寸对不上 |
| 0034/0035 | `GPU_COLOR_OUTPUT` 是给渲染目标用的；加 `GPU_DATA_BUFFER` 与它并存会让 gralloc 拒绝分配 | `AHB allocate failed: 1` |
| 0036 | 数据缓冲必须用 `AHARDWAREBUFFER_FORMAT_BLOB`，配 RGBA8888 无效 | `AHB allocate failed: 1` |
| 0037 | Mali 报 `features=0x4`（DEDICATED_ONLY），导入必须带 `VkMemoryDedicatedAllocateInfo` | 试了，仍未解决 |

修完之后 AHB 侧完全正常：

```
vkr: AHB allocated 4096 bytes, fd=13, type=512   (512 = DMA_BUF)
```

### 但 Mali 还是拒收

```
vkr: vkAllocateMemory FAILED id=6 ret=-2 size=4096 type=0 vft=0x3
```

`-2` = `VK_ERROR_OUT_OF_DEVICE_MEMORY`。AHB 分配成功、fd 有效、
专用分配信息也补了，Mali 依然不接受把这个 gralloc 缓冲按 dma_buf 导入。

**判断：这是 gralloc / 厂商驱动的约束，不是 virglrenderer 能绕过的。**
这条路（AHB 外部分配 + DMA_BUF 导入）到此为止。

### 三条路的最终结论

| 路径 | 结论 |
|---|---|
| DMABUF 导出 | ❌ Mali `features=0x4`，不支持导出 |
| OPAQUE 导出 | ❌ 需要 `-Dminigbm_allocation=true`，当前构建没开 |
| AHB 外部分配 + DMA_BUF 导入 | ❌ 分配成功但 Mali 拒绝导入（-2） |

### 剩下唯一严肃的方向：上 minigbm

`virglrenderer` 的 OPAQUE 路径要求 `ENABLE_GBM_ALLOCATION`，
也就是要一个能用的 `gbm` 库。Android 上就是 **minigbm**
（`android.googlesource.com/platform/external/minigbm`），
而且需要 **MTK 后端**才能拿到 Mali 能访问的 buffer。

这条路的工作量：
1. 拉 minigbm 源码，加 MTK 后端（或复用设备上的 gralloc 实现）
2. 交叉编译成 arm64 Android 库
3. `meson configure -Dminigbm_allocation=true` 重编 virglrenderer
4. 重测

如果 minigbm 也拿不到 Mali 可导入的 buffer，那说明这台机器的
Mali 驱动在 venus 场景下确实不可用，应该转向 **vrend + GLES**
（用 Mali 的 GLES 走 virgl，服务 GL/wined3d 而不是 Vulkan/DXVK）。

---

## 本轮的净收益

虽然 3D 还没跑起来，但：

- AHB 分配器的三个真 bug 全部修掉（尺寸、usage、格式）
- `AHardwareBuffer_allocate` 从失败变成成功
- 三条路径的边界全部用实测数据钉死，不再有猜测空间
- 补丁累计 37 个，全部可重放
