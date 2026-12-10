# venus 提交失败的真根因：guest 映射 blob 失败（MapMemory2）

> 2026-12-10 08:55。`VN_DEBUG=result` 一开就看到了，之前两轮都白猜。

---

## 一句话

`vkCreateFence` 返回 `VK_ERROR_OUT_OF_HOST_MEMORY` **不是**因为 fence 本身，
而是因为它内部要映射一块内存，映射失败后拿不到 reply buffer：

```
MESA-VIRTIO: debug: vn_MapMemory2: VK_ERROR_MEMORY_MAP_FAILED
MESA-VIRTIO: debug: vn_CreateFence: VK_ERROR_OUT_OF_HOST_MEMORY
```

`vkQueueSubmit` 能成功是因为它是「发射后不管」；`vkQueueWaitIdle` 和
`vkCreateFence` 都要等 reply，所以都挂。

---

## 怎么拿到的

在 guest 里加一个环境变量就够了，**不用改任何代码**：

```bash
sudo VN_DEBUG=result \
     VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
     ./fencetest
```

`VN_DEBUG=result` 会让 Mesa venus 的 `vn_error()` 宏把每个返回错误的
`vn_*` 函数名打出来（`vn_common.h:69` 的 `vn_log_result`）。

---

## 为什么之前查不到

宿主侧看不到任何东西，是因为失败发生在 **guest 内部的 mmap**，
根本还没走到 venus ring 提交：

| 观察 | 之前的误解 | 真相 |
|---|---|---|
| 宿主 `vkr_dispatch_vkCreateFence` 从未被调用 | 以为 guest 的 ring 没发出去 | guest 在**发出去之前**就失败了（映射失败） |
| 宿主 proxy socket `Bad file descriptor` | 以为是 per-context fd 传输出错 | 那是 context 销毁时的次生现象 |
| `vkCreateDevice` 正常 | 以为 ring 是通的 | ring 确实通，但 ring 之外还要映射别的东西 |

---

## 当前推断

映射的是 blob（venus 的共享内存）。blob 的 fd 来自宿主，而我们为了让
AHB 的 fd 通过尺寸检查，用 0011 跳过了 `lseek` 校验：

```c
/* vkr_device_memory.c */
if (!allow_zero && (dma_buf_size < 0 || (uint64_t)dma_buf_size < blob_size)) { ... }
```

**跳过检查只是让宿主不再报错，fd 的真实尺寸仍然是未知的（lseek 返回 0/-1）**。
guest 拿这个 fd 去 mmap，驱动按 blob_size 映射，但 fd 实际不可 mmap
→ `VK_ERROR_MEMORY_MAP_FAILED`。

也就是说：AHB 那条路（0001）在 **mmap 层面** 就是走不通的，
不只是尺寸检查的问题。PanVK 当年能用，是因为它自己走 `/dev/mali0`
直接管内存，根本不经过 venus 的 blob 映射。

---

## 下一步要试的两条

1. **`VKR_PREFER_OPAQUE=1`**（0010 补丁）—— 让 blob 走 OPAQUE 类型，
   guest 通过 `hostmem=256M` 的 PCI 窗口映射，而不是 mmap 一个 dma_buf fd。
   这条最可能直接解决，因为 QEMU 已经给了 hostmem 窗口。
2. **修 `is_dma_buf_fd_export_supported`** —— 让 venus 在 Mali 上用
   `VK_EXTERNAL_MEMORY_HANDLE_TYPE_DMA_BUF_BIT_EXT` 正常分配，
   `vkGetMemoryFdKHR` 拿到**真 dma_buf**（lseek 有正确尺寸，可 mmap），
   彻底不用 AHB。之前 `VKR_NO_AHB=1` 报 `mem is not exportable`，
   就是因为这个 flag 为假导致没加导出属性。

---

## 复现环境（.4 设备，无 KVM，TCG）

`gpu/scripts/boot-venus-tcg.sh`。要点：

- 镜像用 **qcow2**（8GB raw 转压缩后 883MB，方便搬运）
- 原始云镜像 `/etc/netplan/` 是**空的**，必须自己写静态配置：
  `10.0.2.15/24`，网关 `10.0.2.2`（slirp 固定网段）
- 还要 `/etc/cloud/cloud.cfg.d/99-disable-network.cfg` 写
  `network: {config: disabled}`，否则 cloud-init 的 netplan 会冲突
- fstab 里 `LABEL=BOOT` / `LABEL=UEFI` 在慢速 TCG 下 udev 来不及，
  要给这两行加 `nofail,x-systemd.device-timeout=5`，否则进 emergency mode
- **slirp 的 DNS 不通**（UDP 53 到 10.0.2.3 和 223.5.5.5 都不行），
  但 TCP NAT 正常 → 把镜像站 IP 写进 `/etc/hosts` 即可：
  `91.189.92.19 ports.ubuntu.com`

---

## 补一个关键区别：SHM blob 能用，device-memory blob 不能用

`src/venus/vkr_context.c` 里 blob 分两条路：

```c
vkr_context_create_resource(ctx, res_id, blob_id, ...)
{
   if (blob_id == 0)
      return vkr_context_create_resource_from_shm(...);        /* memfd */
   return vkr_context_create_resource_from_device_memory(...);  /* AHB / dma_buf */
}
```

- **`blob_id == 0` → SHM（`os_create_anonymous_file`，就是 memfd）**
  这条能 mmap，所以 venus 的 ring 和各种控制结构正常工作 ——
  这就是为什么 `vkCreateInstance` / `vkCreateDevice` 都成功。
- **`blob_id != 0` → device memory（走 AHB / dma_buf）**
  这条 mmap 失败 —— 于是任何需要设备内存的调用（`vkCreateFence`
  内部的 reply buffer、`vkAllocateMemory` 之后的 map）全部挂掉。

所以「设备创建正常但提交失败」不是玄学，是**两条 blob 路径一条通一条不通**。

下一步验证用 `gpu/releases/maptest.c`：它只做「分配 → 绑定 → vkMapMemory → 写入」，
把映射问题从 fence 里剥出来单独看，并打印所有内存类型的 HOST_VISIBLE 属性。
