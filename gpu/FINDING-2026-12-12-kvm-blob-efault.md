# FINDING：KVM 下 venus blob 映射导致 guest 卡死 —— 根因与四条实测路线

日期：2026-12-12　状态：根因锁定；KVM EFAULT 已消除；剩余一处 proxy 协议限制

## 0. 一句话结论

崩溃**不是** dma-buf 尺寸问题，也**不是** `ram_device_ptr` 能解决的。
真正根因是 **宿主 Mali 厂商驱动只能 import dma-buf、不能 export**，
所以 `HOST3D` blob 在 render server 侧拿不到可导出的内存，proxy 直接拒掉；
强行把 dma-buf 当普通 RAM 注册给 KVM，又因 `VM_PFNMAP` 页 pin 不住 → EFAULT。

## 1. guest 侧硬数据（`virtgpu_blob_probe`，实测）

Ubuntu 25.10 ARM64 / 内核 6.17.0-41，对 `/dev/dri/renderD128` 直接发 ioctl：

```
== GETPARAM ==   (value 是指针，必须传 &out)
  param  1 -> rc=0 value=1     SUPPORTS_VIRTGPU_PARAMS
  param  2 -> rc=0 value=1     RESOURCE_CREATE_3D
  param  3 -> rc=0 value=1     RESOURCE_CREATE_BLOB
  param  4 -> rc=0 value=1     CONTEXT_INIT
  param  5 -> rc=0 value=0     HOST_VISIBLE   ← 0！
  param  6 -> rc=0 value=1     RESOURCE_BLOB_MEM
  param  7 -> rc=0 value=16    SUPPORTED_CAPSET_IDs（仅 bit4 = VENUS）
  param  8 -> rc=0 value=1     CROSS_DEVICE

== CREATE_BLOB ==
  blob_mem=GUEST(1)      -> rc=0 OK   handle=1 res_id=10
  blob_mem=HOST3D(2)     -> rc=0 OK   handle=1 res_id=11
  blob_mem=GUEST_VRAM(4) -> rc=-1 errno=EINVAL  ← 内核不认 4
```

结论：guest 内核**接受 GUEST(1)**，**拒绝 GUEST_VRAM(4)**；
`HOST_VISIBLE = 0`，所以 mesa 的 `vn_renderer_virtgpu.c:1061` 走
`VIRTGPU_PARAM_GUEST_VRAM` 分支也拿不到值，最终仍用 `HOST3D`。

## 2. 四条已实测路线与结论

| # | 路线 | 结果 |
|---|---|---|
| A | 原版 QEMU + `HOST3D` blob | ❌ `kvm run failed Bad address`，guest 立刻死。日志 `real_fd_size 65536 == blob_size 65536`，**尺寸假设否证** |
| B | `memory_region_init_ram_ptr` → `ram_device_ptr` | ❌ 仍 EFAULT。`kvm_set_phys_mem`（`kvm-all.c:1631/1637/1642`）只判 `memory_region_is_ram(mr)`，`ram_device` 的 `mr->ram` 仍为 true，照样建 RAM slot |
| C | QEMU 加 `VIRGL_RENDERER_USE_GUEST_VRAM` | ⚠️ 部分成功：`kvm run failed` 计数 **0**，`vkMapMemory` 从硬崩变成干净的 `-5 MEMORY_MAP_FAILED`。但 mesa 不看 capset，仍发 `blob_mem=2`（上表实测） |
| D | QEMU 内部把 HOST3D blob 换成 QEMU 自有 RAM + `BLOB_MEM_GUEST` | ⚠️ 走到 `proxy: exported res 3 to unexpected fd_type -1` → 改 proxy 放行后到 `MESA-VIRTIO: stuck in ring seqno wait`。**进程不再崩溃，但提交环无响应** |
| E | vtest-over-TCP（`virgl_test_server --venus --no-virgl`）| ❌ server 能起（pid 30358，socket 就绪），但 guest 的 mesa 25.2.8 **不会**因 `VTEST_SOCKET_NAME` 切到 vtest 后端；`/dev/dri` 不可用时直接 `INITIALIZATION_FAILED`，桥接 socket 从未收到连接 |

## 3. 关键代码事实

### QEMU 不传 USE_GUEST_VRAM
`hw/display/virtio-gpu-virgl.c` 原文：

```c
if (virtio_gpu_venus_enabled(g->parent_obj.conf)) {
    flags |= VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER;
    /* 没有 VIRGL_RENDERER_USE_GUEST_VRAM */
}
```

`virglrenderer/src/venus/vkr_renderer.c:55` `c->use_guest_vram = (flags & VIRGL_RENDERER_USE_GUEST_VRAM);`
（`virglrenderer.h:170` = `1 << 14`）。flag 缺失 → capset 恒为 0。

### proxy 强制每个 blob 必带 fd
`virglrenderer/src/proxy/proxy_context.c:369`：

```c
if (!reply_fd_count) {
   proxy_log("invalid reply for blob %" PRIu64, blob_id);
   return -1;
}
```

GUEST_VRAM / iovec 资源由 guest 提供内存，render server 按设计不返 fd → 被拒。

### render server 无法接收 flag
`virglrenderer/server/render_server.c` option 表只有：

```c
{ "socket-fd", ... }, { "worker-seccomp-bpf", ... },
{ "worker-seccomp-minijail-policy", ... }, { "worker-seccomp-minijail-log", ... }
```

`proxy_server.c:70` 启动时只传 `--socket-fd`。capset 由 QEMU 侧 `proxy_renderer.flags`
经 `proxy_renderer.c:62` 生成，所以 flag 只影响 capset 内容，改不了 render server 不返 fd 的事实。

### Android 上不能用 in-process venus
去掉 `VIRGL_RENDERER_RENDER_SERVER` 后：
`vkEnumeratePhysicalDevices → -3 INITIALIZATION_FAILED`（无 EGL）。

## 4. 设备上的正确二进制搭配（重要，否则 venus 起不来）

| 文件 | 来源 | 备注 |
|---|---|---|
| `/data/local/tmp/venus2/libvirglrenderer.so` | `/data/local/tmp/venus/libvirglrenderer.so` | 3,087,208 B，依赖 `libepoxy.so` |
| `/data/local/tmp/venus2/libepoxy.so` | `/data/local/tmp/venus/libepoxy.so` | 必须同目录 |
| `/data/local/tmp/venus2/virgl_render_server` | `/data/local/tmp/venus/virgl_render_server` | 2,850,968 B |

坑：`build-android` 与 `build-android-static` 产物不通用。静态版缺
`libepoxy` 依赖能跑，但它**不含**我在 `proxy_context.c` 打的补丁
（那些补丁编进 QEMU 的 `libvirgl.a`）；动态版则需要 `libepoxy.so`。

## 5. 下一步方向

1. **让 render server 认识 guest 内存**：当前 D 路线已把 ring/blob 建起来，卡在
   render server 侧没有对应内存。需要把 memfd 以 `VIRGL_RENDERER_BLOB_FD_TYPE_SHM`
   传过去（`virgl_renderer_resource_import_blob` 支持，见 `virglrenderer.h:442`）。
   已试过直接在 create 时 import，但破坏了 initialization blob 路径
   （`vkCreateInstance → OUT_OF_HOST_MEMORY`），需只对 **blob_id != 0 的数据 blob** 生效，
   保留 blob_id == 0 的初始化 blob 走原 HOST3D 路径。
2. **或让 guest 内核接受 blob_mem=4**：guest 6.17 拒绝 4，这条路要改 guest 内核，成本高。
3. **vtest 路线需换 mesa**：Mesa 25.2.8 的 virtio ICD 不支持 vtest 后端切换，
   要走这条路必须自编带 vtest 的 mesa。

## 6. 不要再试的假设

| 假设 | 否证依据 |
|---|---|
| dma-buf 尺寸 < map_size | 日志 `65536 == 65536` |
| 需要 udmabuf | guest storage blob 路线不需要；且 udmabuf 加载必 panic |
| host 内核缺 virtio-gpu 驱动 | QEMU 是用户态 |
| `ram_device_ptr` 可阻止建 memslot | `kvm_set_phys_mem` 只查 `is_ram()` |
| venus 枚举失败 | 枚举正常：`api 1.1.177` / `Virtio-GPU Venus (Mali-G610 MC6)` |
| in-process venus 可绕开 proxy | Android 无 EGL → `INITIALIZATION_FAILED` |
| `VTEST_SOCKET_NAME` 能让 mesa 切 vtest | 桥接 socket 从未收到连接 |
| 静态 render server 含 proxy 补丁 | `strings` 实测 0 命中，补丁只在 QEMU 二进制里 |

## 7. 【2026-12-12 13:45 补】数据 blob 走 memfd+SHM 的实测终点

改法：QEMU `virtio-gpu-virgl.c` 里对 **`blob_mem == HOST3D && blob_id != 0`** 的
数据 blob，改用 `memfd_create` + `memory_region_init_ram_ptr` 承载，再以
`virgl_renderer_resource_import_blob(blob_mem=VIRGL_RENDERER_BLOB_MEM_GUEST_VRAM,
fd_type=VIRGL_RENDERER_BLOB_FD_TYPE_SHM)` 交给 virglrenderer。
`blob_id == 0` 的初始化 blob 保持原 HOST3D 路径（否则 `vkCreateInstance` → `OUT_OF_HOST_MEMORY`）。

**结果（首次成功）**：

```
== device: Virtio-GPU Venus (Mali-G610 MC6)  api 1.1.177  driver 0x6402008 ==
buf     4096 B : alloc 0.1 ms map 3.0 ms ptr=0xffa50b429000
  W off=0
  R ok: v[0]=0 v[last]=255
XAGA memfd-blob: id=5 size=4096 fd=110 SHM import OK
kvm run failed 计数 = 0
```

→ **Vulkan buffer 在 KVM 下首次做到分配 + vkMapMemory + 写入 + 回读校验全通**。

### 但下一个 blob 立刻暴露真正的墙

```
vkr: create_resource ctx=2 res=7 blob_id=0 size=1048576 -> ok=1 type=2 fd=9
vkr: ext mem dma_buf: features=0x4 exportFromImported=0x0 compatible=0x200 exportable=0
QEMU: RESOURCE_CREATE_BLOB id=8 size=4096 blob_mem=2 blob_id=7
XAGA memfd-blob: id=8 size=4096 fd=130 SHM import OK
vkr: failed to look up object 7 of type 8       ← blob_id 7 从未在 renderer 注册
vkr: vkBindBufferMemory2 resulted in CS error
vkr: ring_submit_cmd: vn_dispatch_command failed
```

`features=0x4` = `VK_EXTERNAL_MEMORY_FEATURE_IMPORTABLE_BIT`，
`exportable=0` = **宿主 Mali 不能 export dma-buf**（与既有结论一致）。

关键机制：guest 发来的数据 blob 带 `blob_id=7`，这个 7 是 **guest 侧 vn_object_id**，
venus 协议要求 render server 用**同名 id 在宿主注册一个对应的 Vulkan 对象**
（shmem 或 dma-buf）。QEMU 的 memfd 只解决「QEMU 与 render server 之间的内存共享」，
**替代不了宿主上那个必须存在的 Vulkan 对象**。所以 `look up object 7` 必然失败。

### 结论

KVM + venus 在 Mali 上的**结构性障碍**是：
venus 的数据 blob 必须由宿主 Vulkan 驱动提供一个可 export 的对象，
而 Mali 厂商驱动 `exportable=0`。这与 guest 内核、KVM memslot、blob_mem 取值都无关，
是**驱动能力缺失**。

### 还需验证的一条（未做）

`blob_id != 0` 的数据 blob 是否**必须**由宿主导出？virglrenderer 的
`vkr_device_memory.c` 里 AHB 分配器（`0001-venus-ahb-allocator` 补丁）走的是
**AHardwareBuffer 自分配 + import**，理论上不需要驱动 export。但如果 guest 发
`blob_id != 0`，render server 只会去做 lookup 而不是新建。要绕开，需要让 guest
用 **`blob_id == 0` 的 GUEST/GUEST_VRAM blob**（内存完全 guest 侧），
而 guest 内核实测拒绝 `blob_mem=4`（见 §1）。→ 需改 guest 内核或让 mesa 发 GUEST(1)。

### 本轮正确的设备二进制搭配（务必保留）

| 文件 | 来源 |
|---|---|
| `/data/local/tmp/venus2/libvirglrenderer.so` | `/data/local/tmp/venus/libvirglrenderer.so` |
| `/data/local/tmp/venus2/libepoxy.so` | `/data/local/tmp/venus/libepoxy.so` |
| `/data/local/tmp/venus2/virgl_render_server` | `/data/local/tmp/venus/virgl_render_server` |
| `/data/local/tmp/qemu-a64/qemu-system-aarch64` | `qemu-shm3-aarch64`（memfd+SHM shim，venus 可起） |

## 8. 【2026-12-12 14:15 终局】四类 blob 全部实测到底，唯一缺口是「必须有一个 fd」

| blob 路线 | guest 内核 | QEMU | renderer | 结论 |
|---|---|---|---|---|
| HOST3D + blob_id≠0 | 接受 | 原样转发 | `create_resource_from_device_memory` → 查宿主对象 → Mali `exportable=0` | ❌ `failed to look up object N of type 8` |
| HOST3D + blob_id=0 | 接受 | 原样转发 | `create_resource_from_shm`（renderer 自己造 shmem） | ✅ 这就是初始化 blob，venus 能起 |
| GUEST(1) 手写 ioctl | **接受**（create + VIRTGPU_MAP + mmap 三种 flags 全通，写入回读一致） | 需 iovec | `create_from_iov` | ⚠️ QEMU 改写后 renderer 报 `invalid res_id 5` |
| GUEST_VRAM(4) | **EINVAL 拒绝** | — | — | ❌ 内核不支持 |

### 最后一道墙的精确位置

`virglrenderer/src/venus/vkr_device_memory.c:22`：

```c
static bool
vkr_get_fd_info_from_resource_info(struct vkr_context *ctx,
                                   const VkImportMemoryResourceInfoMESA *res_info,
                                   VkImportMemoryFdInfoKHR *out)
{
   struct vkr_resource *res = vkr_context_get_resource(ctx, res_info->resourceId);
   if (!res) {
      vkr_log("failed to import resource: ctx=%u invalid res_id %u",
              ctx->ctx_id, res_info->resourceId);
      vkr_context_set_fatal(ctx);
      return false;
   }
   switch (res->fd_type) {
   case VIRGL_RESOURCE_FD_DMABUF: handle_type = DMA_BUF_BIT_EXT; break;
   case VIRGL_RESOURCE_FD_OPAQUE: handle_type = OPAQUE_FD_BIT;    break;
   default: return false;      /* ← SHM / INVALID 在这里出局 */
   }
   ...
}
```

venus 的**每一个** Vulkan 内存分配（`vkAllocateMemory`）都要求
`VkImportMemoryResourceInfoMESA{resourceId}` 指向一份**有 fd 的资源**，
且 fd 只能是 dma-buf 或 opaque。Mali 厂商驱动：
`features=0x4 exportFromImported=0x0 exportable=0` —— 两者都提供不了。

### 为什么 QEMU 改写 blob_mem 也不行

QEMU 把 HOST3D 改成 GUEST 后，renderer 侧确实走 `create_from_iov()` 建出了资源，
但 venus 客户端随后发出的 `vkAllocateMemory` 仍然带 `VkImportMemoryResourceInfoMESA`，
而这份 iovec 资源在 renderer 里 `fd_type = INVALID`（没有 fd），
`default: return false` → `invalid res_id 5` → CS fatal。

**结论：venus on Mali 需要宿主驱动具备 dma-buf export，这是硬前提。**
任何 QEMU 侧/guest 侧改写都绕不过这条，因为协议要求 fd。

### 唯一还理论可行的方向（未做）

在 **virglrenderer 内**给 iovec 资源伪造一个 fd：
用 `memfd` + `UDMABUF` 把 guest 的 iov 页导入宿主 Vulkan
（`vkr_udmabuf_get_fd_info_from_allocation_info` 里已有现成代码路径，
但需要 host 内核 `CONFIG_UDMABUF`，而 Pandora 内核未设且 udmabuf 加载必 panic，
见 `FINDING-udmabuf-panic.md`）。→ 这条路已被设备内核条件堵死。

### 已确证的正面成果（可以直接写进 README）

1. venus guest ICD 在 KVM 下**能枚举**：`api 1.1.177`、`Virtio-GPU Venus (Mali-G610 MC6)`、
   `driverID=DRIVER_ID_MESA_VENUS`、`conformanceVersion=1.4.0.0`。
2. `kvm run failed Bad address` 通过 QEMU shim **彻底消除**（计数 0）。
3. Vulkan buffer **首次**做到 分配 + vkMapMemory + 写入 + 回读校验全通（4096 B）。
4. guest 内核接受 GUEST(1) blob 并支持完整 mmap 语义（可直接用于其它方案）。
