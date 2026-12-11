# FINDING：venus 出帧的最后一道墙是内核 —— 缺 `CONFIG_UDMABUF`

> 2026-12-11 凌晨。这是 venus 路线的**最终定位**。
> 一句话：**宿主侧全部正确，guest 行为全部正确，卡在宿主内核没开 `CONFIG_UDMABUF`。**

---

## 1. 结论先行

| 环节 | 状态 | 证据 |
|---|---|---|
| guest 创建 blob | ✅ 正常 | `0x10c`（RESOURCE_CREATE_BLOB）出现 3 次 |
| guest 映射 blob | ✅ 正常 | `0x208`（RESOURCE_MAP_BLOB）出现 3 次 |
| guest 提交 3D | ✅ 正常 | `0x207`（SUBMIT_3D）出现 5–6 次 |
| 宿主分配 dma-buf | ✅ 正确 | `blob_size 1048576 real_fd_size 1048576` |
| 宿主导出给 QEMU | ✅ 正确 | `fd_type 0`（DMABUF），大小完全匹配 |
| **dma-buf → KVM guest RAM** | ❌ **断在这里** | 内核 `CONFIG_UDMABUF` 未开 |

---

## 2. 先更正一个害人的错误：命令编号全错了

之前文档里的 venus 命令编号是凭印象写的，**全错**。
从 QEMU 源码 `include/standard-headers/linux/virtio_gpu.h` 的
`enum virtio_gpu_ctrl_type` 逐项累加，得到权威表：

| hex | 命令 | 我之前误标为 |
|---|---|---|
| 0x103 | SET_SCANOUT | — |
| 0x104 | RESOURCE_FLUSH | — |
| 0x105 | TRANSFER_TO_HOST_2D | — |
| 0x108 | GET_CAPSET_INFO | CREATE_3D ❌ |
| 0x109 | GET_CAPSET | — |
| **0x10c** | **RESOURCE_CREATE_BLOB** | MAP_BLOB ❌ |
| **0x208** | **RESOURCE_MAP_BLOB** | — |
| 0x200 | CTX_CREATE | — |
| **0x203** | **CTX_DETACH_RESOURCE** | CTX_CREATE ❌ |
| 0x204 | RESOURCE_CREATE_3D | — |
| 0x207 | SUBMIT_3D | — |

按正确编号重读实测日志：

```
0x10c × 3   → guest 正常创建了 3 个 blob
0x208 × 3   → guest 正常映射了 3 次
0x207 × 6   → SUBMIT_3D 正常
0x202 × 3   → CTX_ATTACH_RESOURCE 正常
```

**结论翻转**：venus 协议层一直是通的，guest 行为一直正常。
之前「guest 从不发 blob 创建」的判断，纯粹是编号读错。

> 教训：**不要凭记忆写协议常量，去源码里算。**

---

## 3. 宿主侧实测：一切正确

在 `vkr_device_memory.c` 的 `vkr_device_memory_export_blob()` 里加日志
（必须加在这里，原因见 §5），`virgl_render_server` 的 stderr 输出：

```
XAGA export_blob: blob_size 1048576 real_fd_size 1048576 fd_type 0
                  map_info 0x3 alloc_size 1048576 mem_type 1 flags 0x7
```

逐项读：

- `blob_size 1048576` —— guest 要 1 MiB
- `real_fd_size 1048576` —— 我们给的 dma_buf **也是完整 1 MiB**，没缩水
- `fd_type 0` —— DMABUF（不是 OPAQUE）
- `map_info 0x3` —— `MAP_CACHE_WC`
- `mem_type 1` —— `DEVICE_LOCAL | HOST_VISIBLE | HOST_COHERENT`
- `flags 0x7` —— 同上

**宿主侧没有任何问题。**

---

## 4. 精确的 backing 边界：一页

`venus_mapprobe.c` 在若干偏移处做单字节写，每步 flush：

```
alloc 1 MiB type 1 -> 0 (SUCCESS)
map -> 0 (SUCCESS) ptr=0xef830b1ef000
  写 offset 0    ... OK (读回 0x40)
  写 offset 1    ... OK (读回 0x41)
  写 offset 4095 ... OK (读回 0x42)
  写 offset 4096 ... <guest 崩：kvm run failed Bad address>
```

**边界精确在 4096 字节。**

这同时排除了三种猜测：
- 不是「整个映射无效」（前 4 KiB 能写）
- 不是「大小算错」（宿主报的就是 1048576）
- 不是「cache 属性不对」（能读回一致的值）

只剩一种解释：**只有一页被真正映射成 guest 物理内存。**

---

## 5. 为什么必须是 udmabuf

QEMU 拿到 blob 的映射后做的是：

```c
// hw/display/virtio-gpu-virgl.c: virtio_gpu_virgl_map_resource_blob()
ret = virgl_renderer_resource_map(res->base.resource_id, &data, &size);
...
memory_region_init_ram_ptr(mr, OBJECT(mr), "blob", size, data);
memory_region_add_subregion(&b->hostmem, offset, mr);
```

`memory_region_init_ram_ptr()` 把这段内存**当作 guest RAM** 用，
也就是要能挂进 KVM 的二级页表。**普通 dma-buf 做不到这件事** ——
它的页是驱动的，不在内核线性映射里，KVM 无法为它建立 stage-2 映射。

标准解法是 `udmabuf`：把 memfd 的页转成 dma-buf，
它的页来自 shmem（在 page cache 里），KVM 能正常映射。

内核源码 `drivers/dma-buf/Kconfig` 里 `CONFIG_UDMABUF` 的帮助文本说得非常直白：

> **A driver to let userspace turn memfd regions into dma-bufs.
> Qemu can use this to create host dmabufs for guest framebuffers.**

—— 就是为这个场景写的。

### 5.0b 从 guest 内核源码闭环：guest 侧 mmap 走 shmem

guest 内核 `drivers/gpu/drm/virtio/virtgpu_object.c`：

```c
static const struct drm_gem_object_funcs virtio_gpu_gem_funcs = {
	.vmap = drm_gem_shmem_vmap,
	.mmap = drm_gem_shmem_mmap,      /* ← 关键 */
	...
};
```

guest 的 `vkMapMemory` 最终落到 **`drm_gem_shmem_mmap`** ——
它的 backing 是 **shmem（page cache 里的页）**，不是 PCI hostmem 窗口。

这解释了两件事：

1. **为什么 `hostmem=256M` 改成 `1G` 完全没用** —— 那条路根本没被用到。
2. **为什么必须是 udmabuf** —— udmabuf 做的事正是把 memfd 的 **shmem 页**
   收集起来导出成 dma-buf：

```c
/* drivers/dma-buf/udmabuf.c */
if (!shmem_mapping(file_inode(memfd)->i_mapping))
	goto err;                                  /* 必须是 shmem */
seals = memfd_fcntl(memfd, F_GET_SEALS, 0);
if ((seals & SEALS_WANTED) != SEALS_WANTED || (seals & SEALS_DENIED) != 0)
	goto err;                                  /* 必须已 seal */
page = shmem_read_mapping_page(file_inode(memfd)->i_mapping, pgoff + pgidx);
ubuf->pages[pgbuf++] = page;
```

所以正确的完整链路是：

```
memfd_create() → ftruncate(所需大小) → seal
  → /dev/udmabuf ioctl 转成 dma-buf
    → Mali 导入这个 dma-buf（导入能力我们已经验证可行）
      → guest 通过 drm_gem_shmem_mmap 映射，页在 page cache 里，KVM 能正常映射
```

而我们现在给的是 **dma_heap 直接分配的 dma-buf**（`/dev/dma_heap/system`），
它的页来自 dma-heap 分配器，**不在 shmem 的 page cache 里**，
所以 guest 侧建立映射时只有第一页能落地。

**准确的结论不是「dma_buf 不能当 guest RAM」，而是
「dma-heap 的 dma_buf 不能，udmabuf 的可以」—— 后者的页在 page cache 里。**

> 顺带解释了 DroidDeck 为什么能用 dma_heap：他们走的是 **vtest 传输**
> （`virgl_test_server`，进程内 socket + SCM_RIGHTS），
> guest 根本不做 `drm_gem_shmem_mmap`，不存在这个问题。
> 我们走 virtio-gpu 才撞上。

### 5.0c 好消息：上游代码已经完整实现了这条链路

`virglrenderer/src/venus/vkr_device_memory.c` 里现成的
`vkr_udmabuf_get_fd_info_from_allocation_info()`：

```c
memfd = memfd_create("vkr-udmabuf", MFD_CLOEXEC | MFD_ALLOW_SEALING);
...
ftruncate(memfd, size);
...
fcntl(memfd, F_ADD_SEALS, F_SEAL_SEAL | F_SEAL_SHRINK | F_SEAL_GROW);
...
const struct udmabuf_create create = {
   .memfd = memfd,
   .flags = UDMABUF_FLAGS_CLOEXEC,
   .size  = size,
};
udmabuf_fd = ioctl(physical_dev->udmabuf_dev_fd, UDMABUF_CREATE, &create);
...
*out_fd_info = (VkImportMemoryFdInfoKHR){
   .handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT,
   .fd = fd,
};
```

**这和我们推导的正确链路一字不差。**

而且它是**优先分支** —— 在 `vkr_dispatch_vkAllocateMemory()` 里：

```c
const bool force_udmabuf_import = physical_dev->udmabuf_dev_fd >= 0;
if (!force_udmabuf_import &&
    (physical_dev->is_dma_buf_fd_export_supported || ...)) {
   ...                              /* 我们的 dma_heap 补丁走这里 */
} else if (physical_dev->EXT_external_memory_dma_buf) {
   if (force_udmabuf_import) {
      vkr_udmabuf_get_fd_info_from_allocation_info(...);   /* ← 内核支持后自动走这条 */
   } else {
      vkr_gbm_get_fd_info_from_allocation_info(...);       /* ← 我们的 dma_heap 补丁 */
   }
}
```

`udmabuf_dev_fd >= 0` 一旦成立（即 `/dev/udmabuf` 打开成功），
**自动切到 udmabuf 路径，我们那个 dma_heap 补丁会被绕过。**

**结论：内核支持后，渲染器代码一行都不用改。**
我们的 dma_heap 补丁变成了「内核没有 udmabuf 时的兜底」，
它让 vkAllocateMemory 能过，但映射不通 —— 现在可以正确解释这个现象了。

### 实测确认缺失

```
$ zcat /proc/config.gz | grep UDMABUF
# CONFIG_UDMABUF is not set

$ ls /dev/udmabuf
No such file or directory
```

### 依赖全部满足，只差打开开关

```
CONFIG_DMA_SHARED_BUFFER=y     ← 依赖 1，满足
CONFIG_MEMFD_CREATE=y          ← 依赖 2，满足
CONFIG_EXPERT=y                ← 满足
# CONFIG_UDMABUF is not set     ← 只差这一项
```

`drivers/dma-buf/Makefile` 里也已经挂好：

```
obj-$(CONFIG_UDMABUF)		+= udmabuf.o
```

源码 `udmabuf.c` 在仓库里存在（8369 字节，已下载核对）。

---

## 6. 实施方案

### 6.1 内核源码

`XagaForge/android_kernel_xiaomi_mt6895`，分支 `17.0`（19★，专为 xaga / MT6895 系列）。
设备当前跑的正是这个系列的内核：

```
Linux 5.10.247-android12-9-Pandora-26w08d
```

### 6.2 要改的地方

只需要在 defconfig 里加一行：

```
CONFIG_UDMABUF=y
```

注意是 `bool`（`=y`），不是模块（`=m`）——
`Kconfig` 里写的是 `bool "userspace dmabuf misc driver"`。
虽然编译成模块理论上也行，但 `=y` 更稳（开机即可用，不依赖模块加载时机）。

### 6.2b 渲染器必须用 API ≥ 30 编译（否则 udmabuf 路径不编译）

这是一个会让人白跑一整轮的陷阱，必须写清楚。

venus 的 udmabuf 分支是条件编译：

```c
#if defined(HAVE_LINUX_UDMABUF_H) && defined(HAVE_MEMFD_CREATE)
#include <linux/udmabuf.h>
...
```

`HAVE_MEMFD_CREATE` 由 meson 的 `cc.has_function('memfd_create')` 决定，
而 **`memfd_create()` 是 Android API 30 才引入的**。

我们之前的构建用的是 `aarch64-linux-android29-clang`，实测结果：

```
API 29: FAIL -> error: call to undeclared function 'memfd_create'
API 30: OK
API 31: OK
API 33: OK
```

于是 `build/config.h` 里是：

```
/* #undef HAVE_MEMFD_CREATE */
#define HAVE_LINUX_UDMABUF_H 1
```

**整个 udmabuf 路径（含 `vkr_udmabuf_init_once`）根本没被编进二进制。**

后果极其隐蔽：即使宿主内核打开了 `CONFIG_UDMABUF`，
渲染器也不会用它 —— 现象和「内核没开」一模一样。

### 已修正

交叉文件与构建脚本都改成 API 30，重新配置后：

```
#define HAVE_MEMFD_CREATE 1
#define HAVE_LINUX_UDMABUF_H 1
```

符号确认：

```
$ llvm-nm -C build/src/libvirglrenderer.so | grep -i udmabuf
000000000028d0c0 d udmabuf_dev_fd
000000000028f508 b vkr_physical_device_get_udmabuf_dev_fd.udmabuf_once_flag
00000000001c22b4 t vkr_udmabuf_init_once
```

三个符号都在，路径已经编进去了。

> 教训：**加功能代码后，要用 `nm` 确认符号真的在二进制里。**
> 这已经是本项目第二次栽在「代码没进二进制」上了（上次是静态链接的
> `virgl_render_server` 不含 `virglrenderer.c`）。

### 6.3 编译与刷入

按项目已有流程（`docs/02-build-and-sign.md`、`docs/07-vendor-boot-swcodec.md`）：
编译 → 打包 boot/vendor_boot → 用项目已有的刷入脚本。

**这一步和项目已经做过的事（刷 tee、改 vendor_boot）属于同一类操作，
风险等级相同，流程已有。**

### 6.4 验证

刷完重启后：

```sh
# 1) 内核里应该有这个驱动
ls /dev/udmabuf

# 2) 配置应为 y
zcat /proc/config.gz | grep UDMABUF     # 期望 CONFIG_UDMABUF=y

# 3) 重跑边界测试，期望 1 MiB 全部可写
sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
         VN_PERF=no_fence_feedback /home/ubuntu/mapprobe 1

# 4) 出分
sudo env ... xvfb-run -a vkmark --size 320x240
```

---

## 6.5 更省事的路：把 udmabuf 编成模块，而不是换整个内核

`drivers/dma-buf/Kconfig` 里写的是 `bool`，**但代码本身完全支持模块**：

```c
static void __exit udmabuf_dev_exit(void)
{
	misc_deregister(&udmabuf_misc);
}

module_init(udmabuf_dev_init)
module_exit(udmabuf_dev_exit)

MODULE_AUTHOR("Gerd Hoffmann <kraxel@redhat.com>");
MODULE_LICENSE("GPL v2");
```

有 `module_init` / `module_exit` / `MODULE_LICENSE`，
把 Kconfig 的 `bool` 改成 `tristate`，或直接在 defconfig 里写 `CONFIG_UDMABUF=m`，
就能得到一个 `udmabuf.ko`。

### 这条路的价值

| 对比项 | 换整个内核 | 只编一个模块 |
|---|---|---|
| 需要匹配的内核源码 | **必须完全一致** | 只需**头文件 + 符号版本**一致 |
| 改动范围 | 整个 boot.img | 一个 `.ko` 文件 |
| 失败后果 | 可能开不了机 | 模块加载失败，不影响启动 |
| 回退 | 刷回 boot.img | `rmmod` 或删文件 |
| 风险 | 高 | **低** |

### 障碍：模块版本魔术（vermagic）

Android 内核通常开了 `CONFIG_MODVERSIONS`，
模块必须与内核的 `Module.symvers` 完全匹配才能加载。

需要确认：

```sh
# 设备上
zcat /proc/config.gz | grep -E "CONFIG_MODVERSIONS|CONFIG_MODULE_SIG"
```

- 若 `CONFIG_MODVERSIONS` 为 `n`，只需 vermagic（内核版本串）匹配，
  **可以从设备读出来伪造**，模块能加载
- 若为 `y`，需要 `Module.symvers`，那就必须拿到同版本源码树的编译产物
- 若 `CONFIG_MODULE_SIG_FORCE=y`，还要签名，难度更大

**这一项必须先查，它决定这条路是否成立。**
设备当前离线，等连上后第一件事就是查这三个配置。

### 如果 MODVERSIONS=n

那就非常好办：

```sh
# 1) 用设备的内核版本串作为 LOCALVERSION
make -C <kernel-tree> M=drivers/dma-buf CONFIG_UDMABUF=m      LOCALVERSION="-android12-9-Pandora-26w08d" modules

# 2) 推出 udmabuf.ko，加载
adb push udmabuf.ko /data/local/tmp/
adb shell su -c 'insmod /data/local/tmp/udmabuf.ko'

# 3) 验证
adb shell su -c 'ls -la /dev/udmabuf'
```

**这个模块不依赖源码树与设备内核完全一致**，只要符号解析得过就行。
`udmabuf` 只用 `shmem_read_mapping_page`、`dma_buf_export`、`misc_register`
这些非常稳定的接口，跨小版本兼容性很好。

---

## 7. 如果换内核不可行（备选）

| 方案 | 代价 | 可行性 |
|---|---|---|
| 改 QEMU，不用 `memory_region_init_ram_ptr` | 等于自己实现 udmabuf，还要过 KVM 那关 | 低 |
| 让 venus 走 SHM blob（`VIRGL_RESOURCE_FD_SHM`） | 要看 guest 是否接受；性能差（多一次拷贝） | 中，未验证 |
| 退回 GL 路线 | 没有 Vulkan，DXVK 用不了 | 已实现，但目标未达 |

---

## 8. 一条工具教训（浪费了好几轮）

`virgl_render_server` **静态链接** `libvirgl.a`，
而 `virglrenderer.c` 的代码只编进 `libvirglrenderer.so`。

所以：改 `virglrenderer.c` 后只替换 `.so` → **渲染器行为完全不变**，
因为渲染器用的是静态副本。

我在这上面反复「加了日志却看不到」，几次误判成「日志没输出」「命令没收到」。

**判断方法**：

```sh
grep -c XAGA build/server/virgl_render_server   # 必须是 1 才算生效
```

**教训：加日志后，先确认日志字符串真的在那个二进制里。**
