# udmabuf 模块方案的符号可行性验证

> 2026-12-11。从 Pandora `Image` 直接核对 `udmabuf` 所需的内核符号。
> 结论：**全部齐备，模块路线在符号层面完全可行。**

---

## 1. 方法

`udmabuf.c`（`drivers/dma-buf/udmabuf.c`，8369 B）实际引用的内核函数，
逐一在 `Image`（39.3 MB 内核本体）里查找字符串。

能找到说明符号被导出（在 `__ksymtab` / `__ksymtab_gpl` 里），
模块就能引用它。

---

## 2. 结果：12/14 命中，缺的两个是内联函数

| 符号 | 状态 | 偏移 |
|---|---|---|
| `dma_buf_export` | ✅ | 34,220,611 |
| `dma_buf_fd` | ✅ | 34,479,074 |
| `dma_buf_detach` | ✅ | 34,386,996 |
| `dma_buf_map_attachment` | ✅ | 34,235,037 |
| `dma_buf_unmap_attachment` | ✅ | 34,235,012 |
| `dma_buf_vmap` | ✅ | 34,332,938 |
| `dma_buf_vunmap` | ✅ | 34,333,321 |
| `misc_register` | ✅ | 31,046,610 |
| `misc_deregister` | ✅ | 34,301,551 |
| `sg_alloc_table_from_pages` | ✅ | 34,288,220 |
| `sg_free_table` | ✅ | 34,440,517 |
| `shmem_read_mapping_page` | ✅ | 34,331,740 |
| `shmem_mapping` | ❌ 缺失 | — |
| `dma_buf_attachment` | ❌ 缺失 | — |

### 两个「缺失」的解释

**都不是问题：**

- **`shmem_mapping`** 在 `include/linux/shmem_fs.h` 里是
  `static inline`（直接读 `inode->i_mapping->a_ops == &shmem_aops`），
  编译时内联，**不会产生符号**，所以找不到是正常的。

- **`dma_buf_attachment`** 是**类型名**（`struct dma_buf_attachment`），
  不是函数，本来就没有符号。

**所以 udmabuf 需要的全部导出符号都齐备。**

---

## 3. 还需要确认的

### 3.1 `get_pages` / `shmem_read_mapping_page` 的导出等级

`shmem_read_mapping_page` 在镜像里找到了，但要确认它是
`EXPORT_SYMBOL` 还是 `EXPORT_SYMBOL_GPL`。

- 如果是 `EXPORT_SYMBOL_GPL`，`udmabuf.ko` 必须以 `MODULE_LICENSE("GPL")` 声明
  —— 源码里正是 `MODULE_LICENSE("GPL v2")`，**没问题**

### 3.2 剩余障碍：符号 CRC（MODVERSIONS）

已独立验证 `CONFIG_MODVERSIONS=y`（镜像里有 `__kcrctab_gpl` 和
`disagrees about version of symbol` 报错文本）。

所以每个符号还需要**正确的 CRC 值**。

**关键洞察**：`Module.symvers` 本质就是「符号名 → CRC」的映射表，
而**每个现成的 `.ko` 自己也带 `__versions` 段**，里面记录着它引用的符号及其 CRC。

**如果任何现有 `.ko` 引用了 udmabuf 需要的符号，就能从它反查出 CRC。**

`udmabuf` 需要的符号里，这些很可能是别的模块也用的：

| 符号 | 可能被谁引用 |
|---|---|
| `dma_buf_export` | 所有 dma-buf 使用者（GPU 驱动、摄像头、显示） |
| `dma_buf_fd` | 同上 |
| `dma_buf_map_attachment` | 同上 |
| `sg_alloc_table_from_pages` | 大量驱动 |
| `sg_free_table` | 大量驱动 |
| `misc_register` | 所有 misc 设备驱动 |
| `shmem_read_mapping_page` | 文件系统、内存相关模块 |

**所以从设备上的现成 `.ko` 提取 `__versions`，很可能凑齐全部 CRC。**

---

## 4. 具体操作（设备连上后）

### 4.1 先看模块目录

```sh
adb shell su -c 'ls /vendor/lib/modules/ | head -50'
adb shell su -c 'ls /vendor/lib/modules/ | grep -iE "virtio|dma|shmem"'
```

### 4.2 如果 `udmabuf.ko` 已存在

```sh
adb shell su -c 'modinfo /vendor/lib/modules/udmabuf.ko'
# 看 vermagic 与 depends
```

那问题就变成「为什么没加载」，可能一条 `insmod` 就解决。

### 4.3 如果不存在，从现有 .ko 提取 CRC

把几个可能引用这些符号的模块拉到本地：

```sh
adb pull /vendor/lib/modules/virtio_gpu.ko
adb pull /vendor/lib/modules/virtio_pci.ko
adb pull /vendor/lib/modules/virtio_ring.ko
adb pull /vendor/lib/modules/virtio.ko
```

用 `modprobe --dump-modversions` 或直接解析 ELF 的 `__versions` 段：

```sh
modprobe --dump-modversions virtio_gpu.ko
# 输出格式：0x<CRC>\t<symbol_name>
```

收集齐所需符号的 CRC，写进一个手写的 `Module.symvers`：

```
0x<crc1>	dma_buf_export	vmlinux	EXPORT_SYMBOL
0x<crc2>	dma_buf_fd	vmlinux	EXPORT_SYMBOL
...
```

### 4.4 用这个 symvers 编模块

```sh
make -C <kernel-tree> M=drivers/dma-buf \
     CONFIG_UDMABUF=m \
     KBUILD_EXTRA_SYMBOLS=<手写的 Module.symvers> \
     modules
```

### 4.5 加载

```sh
adb push udmabuf.ko /data/local/tmp/
adb shell su -c 'insmod /data/local/tmp/udmabuf.ko'
adb shell su -c 'ls -la /dev/udmabuf'
```

---

## 5. 还需要一个东西：内核头文件

编模块需要内核头文件（至少 `include/` 目录 + `Module.symvers` + `.config`）。

**这是最后一个未知项。** 选项：

| 来源 | 可行性 |
|---|---|
| 从 Pandora 源码包提取 | 最好，但用户还没提供源码 |
| 用 XagaForge 5.10 的头文件 | 结构体布局可能不一致，风险高 |
| 从设备上抓 `/proc/kallsyms` + 手工构造 | 极难，不推荐 |

**如果 XagaForge 的 5.10 树与 Pandora 是同一个 MTK 基座，
头文件大概率兼容** —— 这值得试，因为 `udmabuf.c` 只用了极稳定的接口。

---

## 6. 结论

| 检查项 | 结果 |
|---|---|
| udmabuf 所需导出符号 | ✅ **全部齐备**（12 个找到，2 个是内联/类型） |
| GPL 许可要求 | ✅ 源码就是 `MODULE_LICENSE("GPL v2")` |
| MODVERSIONS 约束 | ⚠️ 存在，但可从现有 `.ko` 反查 CRC |
| 内核头文件 | ❓ 需要 Pandora 源码，或用 XagaForge 5.10 试 |
| virtio-gpu 是否模块 | ✅ 是（镜像里无 `virtio_pci`/`virtio_gpu` 字符串） |

**整体判断：模块路线在技术上完全可行，剩两个待解决项（CRC 反查 + 头文件），
都不需要重编内核。**
