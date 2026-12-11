# 从内核 Image 提取符号 CRC —— CRC 难题彻底解决

> 2026-12-11 实测。这是编译 `udmabuf.ko` 的最后一块拼图。

---

## 1. 问题

设备内核 `CONFIG_MODVERSIONS=y`，模块加载时内核会校验每个引用符号的 CRC。
CRC 不对就拒绝加载：

```
met_gpu_api: disagrees about version of symbol module_layout
```

但：

- 设备上没有 `Module.symvers`
- 没有内核源码
- `CONFIG_DEBUG_INFO_BTF` 未设置（BTF 不可用）
- kallsyms 里**没有** `__crc_<symbol>` 这种符号名（5.10 已改名）
- `/vendor/lib/modules` 的 222 个模块是**原厂 5.10.226** 编译的，
  CRC 与 Pandora 5.10.247 不同

---

## 2. 三个关键发现

### 2.1 vermagic 检查被关闭，CRC 检查开着

实测两个未加载的原厂模块（vermagic 都是 5.10.226，内核是 5.10.247）：

| 模块 | 结果 | 说明 |
|---|---|---|
| `cmdq-test.ko` | `Module cmdq_test is blacklisted` | 被黑名单拦，**没有 vermagic 错误** |
| `met_gpu_api.ko` | `disagrees about version of symbol module_layout` | **CRC 检查生效** |

推论：

- **vermagic 不匹配不会阻止加载**（Pandora patch 掉了 `same_magic()` 检查）
- **CRC 必须精确匹配**

这是个好消息 + 一个约束：vermagic 可以随便写，但 CRC 必须对。

### 2.2 CRC 表在 kallsyms 里有边界符号

```
$ grep kcrctab /proc/kallsyms
ffffffc00a08b8e0 R __start___kcrctab
ffffffc00a0918ac R __start___kcrctab_gpl
ffffffc00a0918ac R __stop___kcrctab
ffffffc00a099f50 R __stop___kcrctab_gpl
```

（前提：`kptr_restrict` 从 2 改成 0，否则地址全是 0）

### 2.3 段大小严格对应

```
__start___ksymtab     = 0xffffffc00a060590
__stop___ksymtab      = 0xffffffc00a0724f4     → 73572 字节 / 12 = 6131
__start___kcrctab     = 0xffffffc00a08b8e0
__stop___kcrctab      = 0xffffffc00a0918ac     → 24524 字节 /  4 = 6131  ✓

__start___ksymtab_gpl = 0xffffffc00a0724f4
__stop___ksymtab_gpl  = 0xffffffc00a08b8e0     → 103404 字节 / 12 = 8617
__start___kcrctab_gpl = 0xffffffc00a0918ac
__stop___kcrctab_gpl  = 0xffffffc00a099f50     → 34468 字节 /  4 = 8617  ✓
```

**两个表的符号数完全一致**，说明第 i 个 ksymtab 项对应第 i 个 kcrctab 项。

---

## 3. 提取方法

### 3.1 内核基址

```
$ grep -E " _text$" /proc/kallsyms
ffffffc008000000 T _text
```

基址 = `0xffffffc008000000`

### 3.2 地址到文件偏移

Pandora 包里的 `Image` 是**未压缩**的 raw binary（39,282,760 字节）。

```
文件偏移 = 虚拟地址 - 基址
```

### 3.3 kernel_symbol 结构（ARM64 + CONFIG_HAVE_ARCH_PREL32_RELOCATIONS）

```c
struct kernel_symbol {
    int value_offset;      // 符号地址 = &value_offset + value_offset
    int name_offset;       // 名字地址 = &name_offset  + name_offset
    int namespace_offset;
};  // 共 12 字节，偏移量是相对自身字段位置的
```

### 3.4 验证（拿 dma_buf_export 试）

```
__ksymtab_dma_buf_export = 0xffffffc00a07c1cc
文件偏移 = 0x207c1cc

读 12 字节: 94 86 8e fe 73 68 02 00 57 dd 06 00
value_offset     = 0xfe8e8694 = -24213868
name_offset      = 0x00026873 = 157811

算出符号地址 = 0xffffffc00a07c1cc + (-24213868) = 0xffffffc008964860
实际 dma_buf_export                          = 0xffffffc008964860  ✓

算出名字地址 = 0xffffffc00a07c1cc + 4 + 157811 = 0xffffffc00a0a2a43
实际 __kstrtab_dma_buf_export                 = 0xffffffc00a0a2a43  ✓
读出内容: "dma_buf_export"                                          ✓
```

**三重验证全部通过**，方法正确。

### 3.5 定位 CRC

`dma_buf_export` 是 `EXPORT_SYMBOL_GPL`，所以它在 gpl 段：

```
索引 = (0x0a07c1cc - 0x0a0724f4) / 12 = 40152 / 12 = 3346
CRC 地址 = 0x0a0918ac + 3346 × 4 = 0x0a094cf4
```

---

## 4. 结果：udmabuf 需要的全部 CRC

从 `pandora-kernel/Image` 提取（脚本 `gpu/scripts/extract-crc-from-image.py`）：

| 符号 | CRC |
|---|---|
| `module_layout` | **0x793b17ef** |
| `dma_buf_export` | 0x97bd431f |
| `dma_buf_fd` | 0x62d45100 |
| `dma_buf_detach` | 0xdeac54a3 |
| `dma_buf_map_attachment` | 0xeb49572b |
| `dma_buf_unmap_attachment` | 0x5dc21616 |
| `dma_buf_vmap` | 0xa5a8cba1 |
| `dma_buf_vunmap` | 0x0f482b5a |
| `misc_register` | 0x6dbadb6f |
| `misc_deregister` | 0xaa37d23e |
| `sg_alloc_table_from_pages` | 0xad446828 |
| `sg_free_table` | 0x7f5b4fe4 |
| `shmem_read_mapping_page_gfp` | 0x9901f1d4 |

### 两个交叉验证

1. **`module_layout = 0x793b17ef`**
   与 Pandora 自带模块（`crypto_zstdp.ko`、`perfmgr.ko`）的 `__versions` 段**完全一致** ✓

2. **`sg_free_table = 0x7f5b4fe4`**
   与原厂 5.10.226 模块的一致 —— 说明这个符号确实没变，进一步印证提取正确 ✓

---

## 4.5 决定性验证：改对 CRC 后错误消失

拿原厂模块 `met_gpu_api.ko` 做对照实验（它的 `module_layout` CRC 是原厂的 `0x7c24b32d`）。

### 修改前

```
$ insmod met_gpu_api.ko
met_gpu_api: disagrees about version of symbol module_layout
```

### 用脚本把 CRC 改成 `0x793b17ef` 后

```
$ python patch-modversions.py met_gpu_api.ko --set module_layout=0x793b17ef
  PATCH module_layout  0x7c24b32d -> 0x793b17ef
改动 1  不变 0  未知 19

$ insmod met_gpu_api.ko
（不再报 module_layout 错误）

$ dmesg
met_gpu_api: Unknown symbol met_gpu_api_ready (err -2)
met_gpu_api: Unknown symbol mtk_get_gpu_loading_symbol (err -2)
met_gpu_api: Unknown symbol mtk_get_gpu_block_symbol (err -2)
...
```

**错误从「CRC 不匹配」变成了「依赖符号缺失」** —— 这正是期望的结果：

- `module_layout` 的 CRC 校验**已经通过**
- 剩下的 `Unknown symbol` 是因为依赖的 `met.ko` 没加载，与 CRC 无关

**这证明 CRC 提取和注入方法都是正确的。**

---

## 5. 可直接用的源码片段

```c
MODULE_INFO(vermagic, VERMAGIC_STRING);
MODULE_INFO(crc_module_layout, "0x793b17ef");
MODULE_INFO(crc_dma_buf_export, "0x97bd431f");
MODULE_INFO(crc_dma_buf_fd, "0x62d45100");
MODULE_INFO(crc_dma_buf_detach, "0xdeac54a3");
MODULE_INFO(crc_dma_buf_map_attachment, "0xeb49572b");
MODULE_INFO(crc_dma_buf_unmap_attachment, "0x5dc21616");
MODULE_INFO(crc_dma_buf_vmap, "0xa5a8cba1");
MODULE_INFO(crc_dma_buf_vunmap, "0x0f482b5a");
MODULE_INFO(crc_misc_register, "0x6dbadb6f");
MODULE_INFO(crc_misc_deregister, "0xaa37d23e");
MODULE_INFO(crc_sg_alloc_table_from_pages, "0xad446828");
MODULE_INFO(crc_sg_free_table, "0x7f5b4fe4");
MODULE_INFO(crc_shmem_read_mapping_page_gfp, "0x9901f1d4");
```

> 注意：正常编译时 `modpost` 会自动生成这些，不需要手写。
> 这里列出来是作为「编译环境不完整时」的兜底，以及验证用。

---

## 6. 剩余问题：头文件

CRC 解决了，还差编译所需的**内核头文件**。

| 来源 | 可行性 |
|---|---|
| 设备上的 `Module.symvers` | ❌ 不存在 |
| 设备上的内核源码 | ❌ 不存在 |
| BTF 导出 | ❌ `CONFIG_DEBUG_INFO_BTF` 未设置 |
| XagaForge 5.10 树 | ⚠️ 版本 5.10.269 vs 5.10.247，可能有差异 |
| Pandora 源码 | ❓ 需问提供者 |

**关键判断**：`udmabuf` 只用到 `dma_buf_*` / `misc_*` / `sg_*` 这些**极稳定的接口**，
而且我们已经有了正确的 CRC，所以用 XagaForge 头文件编译是可行的。

风险点：`struct dma_buf_ops` 的成员布局。但它只在导出 dma-buf 时被调用，
如果布局错了，运行时会崩而不是加载时被拒 —— 可以通过测试发现。

---

## 7. 复现方法

```sh
# 1. 关掉 kptr_restrict（临时）
adb shell su -c 'echo 0 > /proc/sys/kernel/kptr_restrict'

# 2. 采集段边界
adb shell su -c 'grep -E "kcrctab|_text$" /proc/kallsyms'

# 3. 把边界填进脚本的 SECTIONS 常量

# 4. 提取
python gpu/scripts/extract-crc-from-image.py pandora-kernel/Image \
    module_layout dma_buf_export misc_register
```

换设备或换内核必须重新采集边界 —— 地址会变。

---

## 8. 这次踩过的坑

1. **别信 `/vendor/lib/modules` 的 CRC** —— 那是原厂 5.10.226 的，与 Pandora 5.10.247 不同。
   只有 5 个符号的 CRC 有明显冲突，但 `dma_buf_*` 这类符号在原厂模块里没有 Pandora 参照，
   无法判断是否变了 —— **必须从 Image 提取**。
2. **kallsyms 没有 `__crc_` 符号**，别浪费时间 grep。
3. **`insmod` 返回 0 不代表加载成功** —— 要看 dmesg。
   `cmdq_test` 返回 0 但实际是 `blacklisted`。
4. **`kptr_restrict=2` 时 kallsyms 地址全是 0**，必须先改 0。
