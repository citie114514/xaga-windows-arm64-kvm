# udmabuf 编译的三个真实障碍（及解法）

> 2026-12-11 实测。这些是实际挡路的东西，不是猜测。

---

## 障碍 1：`CONFIG_CFI_CLANG=y` + 完整 LTO

Pandora 内核的加固配置：

```
CONFIG_LTO_CLANG=y
CONFIG_LTO_CLANG_FULL=y          ← 完整 LTO
CONFIG_CFI_CLANG=y               ← CFI 强制（非 permissive）
CONFIG_CFI_CLANG_SHADOW=y
CONFIG_SHADOW_CALL_STACK=y
CONFIG_ARM64_BTI=y
CONFIG_ARM64_PTR_AUTH=y
CONFIG_CC_VERSION_TEXT="... clang version 12.0.5 ..."
CONFIG_CLANG_VERSION=120005
```

而本机只有 NDK r27b 的 **clang 18.0.2**。

### 好消息：CFI 缺失不会阻止加载

从 XagaForge 的 `kernel/module.c` 的 `cfi_init()`（Android GKI 补丁）：

```c
static void cfi_init(struct module *mod)
{
#ifdef CONFIG_CFI_CLANG
	rcu_read_lock_sched();
	mod->cfi_check = (cfi_check_fn)
		find_kallsyms_symbol_value(mod, "__cfi_check");
	init = (initcall_t *)
		find_kallsyms_symbol_value(mod, "__cfi_jt_init_module");
	exit = (exitcall_t *)
		find_kallsyms_symbol_value(mod, "__cfi_jt_cleanup_module");
	rcu_read_unlock_sched();

	/* Fix init/exit functions to point to the CFI jump table */
	if (init) mod->init = *init;
	if (exit) mod->exit = *exit;

	cfi_module_add(mod, module_addr_min);
#endif
}
```

**没有 NULL 检查，没有报错**。找不到 `__cfi_check` 就设为 NULL 继续走。

### 坏消息：函数指针调用仍受 CFI 保护

udmabuf 用到两张函数指针表：

- `struct dma_buf_ops`（内核会调用 `map_attachment` / `mmap` / `vmap` 等）
- `struct file_operations`（`unlocked_ioctl`）

内核做间接调用时会检查目标函数的 CFI 类型哈希。如果模块没带正确的 CFI 签名，检查失败会触发 `__cfi_check_fail`。

### 待验证：clang 18 的 CFI 哈希是否与 clang 12 兼容

CFI 类型哈希的算法（LLVM `CodeGenModule::getCFITypeHash`）：
```cpp
llvm::hash_code CodeGenModule::getCFITypeHash(StringRef TypeId) {
  return llvm::hash_value(TypeId);
}
```
基于类型名字符串的哈希，**算法本身跨版本相对稳定**。但 `-fsanitize=cfi` 的实现在 12 → 18 之间有变化。

**结论：只能实测**。编出来加载试试，崩了就换方案。

---

## 障碍 2：三个必需的符号未导出

查 `/proc/kallsyms` 的 `__ksymtab_*`（`kptr_restrict` 要先改 0）：

| 符号 | udmabuf 用途 | 是否导出 |
|---|---|---|
| `memfd_fcntl` | 检查 memfd 的 seal 状态 | ❌ **未导出** |
| `dma_map_sgtable` | 映射 sg_table | ❌ **未导出** |
| `dma_unmap_sgtable` | 解除映射 | ❌ **未导出** |

### 解法：`dma_map_sgtable` / `dma_unmap_sgtable` → 用底层 API

`dma_map_sgtable` 本身就是 `dma_map_sg_attrs` 的包装：

```c
// 内核原实现
int dma_map_sgtable(struct device *dev, struct sg_table *sgt,
                    enum dma_data_direction dir, unsigned long attrs)
{
    int nents = dma_map_sg_attrs(dev, sgt->sgl, sgt->orig_nents, dir, attrs);
    if (nents < 0)
        return nents;
    sgt->nents = nents;
    return 0;
}
```

而 `dma_map_sg_attrs` / `dma_unmap_sg_attrs` **都已导出** ✓

所以直接内联这段逻辑即可：

```c
// 改前
ret = dma_map_sgtable(dev, sg, direction, 0);
if (ret < 0)
    goto err;

// 改后
ret = dma_map_sg_attrs(dev, sg->sgl, sg->orig_nents, direction, 0);
if (ret < 0)
    goto err;
sg->nents = ret;
```

### 解法：`memfd_fcntl` → 去掉 seal 检查

`memfd_fcntl` 存在（`ffffffc0083f3140 T memfd_fcntl`）但**没有 `__ksymtab_memfd_fcntl`**，
所以模块用不了。

它读的 `struct memfd_inode` 定义在 `mm/memfd.c` 里，是**文件内私有类型**，
外部无法直接访问 `seals` 字段。

**唯一可行方案：去掉这段检查。**

原代码：
```c
seals = memfd_fcntl(memfd, F_GET_SEALS, 0);
if (seals == -EINVAL)
    goto err;
ret = -EINVAL;
if ((seals & SEALS_WANTED) != SEALS_WANTED ||
    (seals & SEALS_DENIED) != 0)
    goto err;
```

这是**安全加固**（防止 memfd 被导出后又被修改）。
去掉不影响核心功能：调用方（QEMU）自己创建并持有 memfd，是可信的。

**保留的检查**：`shmem_mapping(file_inode(memfd)->i_mapping)`
—— 确保确实是 shmem 文件，这个必须有。

---

## 障碍 3：`/vendor/lib/modules` 的 CRC 不能用

222 个模块的 vermagic 是 **`5.10.226-android12-9-g8e1a18c8f218`**，
而设备跑的是 **`5.10.247-android12-9-Pandora-26w08d`**。

CRC 冲突只有 5 个符号，但 `dma_buf_*` 这类符号在原厂模块里没有 Pandora 参照，
**无法判断是否变了**。

### 解法：从内核 Image 直接提取

详见 [`FINDING-crc-extraction-solved.md`](FINDING-crc-extraction-solved.md)。
已拿到全部所需符号的精确 CRC，并用对照实验验证过。

---

## 完整修改清单

`gpu/releases/udmabuf-patched.c` 相对上游 5.10 的改动：

| 位置 | 改动 | 原因 |
|---|---|---|
| `get_sg_table()` | `dma_map_sgtable` → `dma_map_sg_attrs` + 手动设 `nents` | 前者未导出 |
| `put_sg_table()` | `dma_unmap_sgtable` → `dma_unmap_sg_attrs` | 前者未导出 |
| `udmabuf_ioctl_create_list()` | 删掉 `memfd_fcntl` seal 检查 | 前者未导出且无替代 |
| 变量声明 | 删掉 `unsigned int seals;` | 不再使用 |

生成脚本见下节。

---

## 编译所需的符号 CRC（完整）

```
module_layout                    0x793b17ef
dma_buf_export                   0x97bd431f
dma_buf_fd                       0x62d45100
dma_buf_detach                   0xdeac54a3
dma_buf_map_attachment           0xeb49572b
dma_buf_unmap_attachment         0x5dc21616
dma_buf_vmap                     0xa5a8cba1
dma_buf_vunmap                   0x0f482b5a
misc_register                    0x6dbadb6f
misc_deregister                  0xaa37d23e
sg_alloc_table_from_pages        0xad446828
sg_free_table                    0x7f5b4fe4
shmem_read_mapping_page_gfp      0x9901f1d4
dma_map_sg_attrs                 0xb7dfc3a2
dma_unmap_sg_attrs               0x95dff3c7
dma_sync_sg_for_cpu              0xc04b4006
dma_sync_sg_for_device           0x910591ef
fget                             0xc63e2221
fput                             0xae766a9b
kfree                            0x037a0cba
memdup_user                      0x9291cd3b
vm_insert_page                   0xe297582c
```

**内联函数不需要 CRC**（编译时展开）：
`file_inode`、`get_page`、`put_page`、`kzalloc`、`kmalloc_array`、`shmem_mapping`

---

## 当前进度

| 步骤 | 状态 |
|---|---|
| 拿到真实 CRC | ✅ 完成并验证 |
| 解决未导出符号 | ✅ 代码已改好 |
| 拿到内核源码 | ⏳ GitHub archive 反复截断，改用 kernel.org |
| 编译 | ⬜ 待源码到位 |
| 加载测试 | ⬜ |
| CFI 兼容性 | ⬜ **最大不确定性** |
