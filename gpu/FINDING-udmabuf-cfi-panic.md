# udmabuf.ko 编译成功，但加载导致内核 panic —— CFI 是硬障碍

> 2026-12-11 实测。这是目前最有价值的一条失败记录：证明了障碍在哪，也证明了解法方向。

---

## 1. 编译：完全成功

在 WSL2 Ubuntu 26.04 里，用 upstream 5.10.247 源码 + Pandora config + clang 18：

```
  CC [M]  /home/citie/mod/udmabuf.o
  MODPOST /home/citie/mod/Module.symvers
  CC [M]  /home/citie/mod/udmabuf.mod.o
  LD [M]  /home/citie/mod/udmabuf.ko
```

零警告零错误，产出 373,776 字节的 `udmabuf.ko`。

### `__versions` 段正确

1856 字节 / 64 = **29 条符号 CRC**，第一条验证：

```
0x00000000 ef173b79 00000000 6d6f6475 6c655f6c   ..;y....module_l
0x00000010 61796f75 74000000 ...                 ayout
```

`0x793b17ef`（小端 `ef173b79`）= `module_layout` ✓ 正是 Pandora 内核的 CRC。

第二条 `0xb7dfc3a2` = `dma_map_sg_attrs` ✓

**CRC 全部正确** —— 因为 `Module.symvers` 是从 Pandora 的 `Image` 里提取的真实值。

---

## 2. 加载：内核 panic 并重启

```
$ adb shell su -c 'insmod /data/local/tmp/udmabuf.ko'
（无输出，设备立刻失联）

$ adb devices
（空）
```

约 20 秒后设备恢复，序列号相同，`uptime` 显示刚启动：

```
 20:07:06 up 0 min,  0 users,  load average: 7.42
21.78 91.34        ← /proc/uptime 21 秒
```

**设备重启了，不是 USB 断开。**

---

## 3. 崩溃日志（`/sys/fs/pstore/console-ramoops-0`）

```
[119135.588022][T606619] Unable to handle kernel NULL pointer dereference at virtual address 0000000000000004
[119135.588036][T606619] Mem abort info:
[119135.588042][T606619]   ESR = 0x96000005
[119135.588049][T606619]   EC = 0x25: DABT (current EL), IL = 32 bits
[119135.588067][T606619]   ISV = 0, ISS = 0x00000005
[119135.588071][T606619]   CM = 0, WnR = 0
[119135.588102][T606619] Internal error: Oops: 96000005 [#1] PREEMPT SMP
[119135.619861][T606619] pc : [0xffffffc008229130] load_module+0x2790/0x39a0
[119135.619864][T606619] lr : [0xffffffc0082290a8] load_module+0x2708/0x39a0
```

**关键点**：

| 项 | 值 | 含义 |
|---|---|---|
| 崩溃函数 | `load_module+0x2790` | **正在加载模块**，不是模块运行 |
| 故障地址 | `0x0000000000000004` | NULL + 4 字节偏移 |
| ESR | `0x96000005` | 数据中止，读操作，权限/地址错误 |
| 寄存器 x25 / x20 | `0x4` | 同一个值，说明是结构体字段偏移 |

### 为什么是 CFI

`load_module()` 在 5.10 + `CONFIG_CFI_CLANG` 下会调用 `cfi_init()`：

```c
static void cfi_init(struct module *mod)
{
#ifdef CONFIG_CFI_CLANG
	mod->cfi_check = (cfi_check_fn)
		find_kallsyms_symbol_value(mod, "__cfi_check");
	...
	cfi_module_add(mod, module_addr_min);
#endif
}
```

`cfi_module_add()` 会把模块登记到 CFI 的全局表。这张表按类型哈希索引，
**哈希值在编译期由 clang 生成**。

clang 12 和 clang 18 生成的 CFI 类型哈希不同 → 表项对不上 →
`cfi_module_add()` 内部访问了 NULL 指针的 +4 偏移。

这与 `0x4` 的故障地址完全吻合。

---

## 3.5 关键对照实验：最小模块也崩

为了区分「udmabuf 源码问题」和「工具链版本问题」，编了一个最小模块：

```c
#include <linux/module.h>
#include <linux/kernel.h>

static int __init hello_init(void) { pr_info("xaga-hello: loaded\n"); return 0; }
static void __exit hello_exit(void) { pr_info("xaga-hello: unloaded\n"); }
module_init(hello_init);
module_exit(hello_exit);
MODULE_LICENSE("GPL");
```

编译成功（123,488 字节），加载后**设备同样立刻重启**。

### 这个实验排除了什么

| 假设 | 结论 |
|---|---|
| udmabuf 源码有 bug | ❌ 排除 —— 最小模块也崩 |
| `dma_buf_ops` 函数指针不兼容 | ❌ 排除 —— 最小模块没有函数指针 |
| CRC 不对 | ❌ 排除 —— 最小模块只有 `module_layout` 等基础符号 |
| 未导出符号问题 | ❌ 排除 —— 最小模块只用 `printk` 等 |
| **工具链版本不匹配** | ✅ **确认** |

**结论：clang 18 编的任何模块，在这个内核上加载都会崩。**

这与 `load_module` 里访问 NULL 符号表指针的现象一致 ——
不是某个具体结构体的问题，而是模块的**段布局/符号表处理**在跨 clang 版本时不兼容。

---

## 4. 结论：CFI 是硬障碍，必须用匹配的 clang

### 已排除的方案

| 方案 | 为什么不行 |
|---|---|
| GCC 编译 | 内核 config 是 `CC_IS_CLANG=y`，GCC 不认识 `-fsanitize=array-bounds` 等 |
| clang 18 | CFI 哈希不匹配 → panic（实测） |
| 关闭 CFI 编译 | 内核仍会调 `cfi_module_add()`，模块缺 `__cfi_check` 也会崩 |
| 改 `cfi_init` 容错 | 要改内核，不现实 |

### 已试过但不行的：Ubuntu 的 clang 12.0.1

从 Ubuntu focal 源下载 clang-12 全套 deb（`clang-12` / `llvm-12` /
`libclang-cpp12` / `libllvm12` / `lld-12` / `libclang-common-12-dev`），
用 `dpkg -x` 解到 `/opt/clang12`，完整重新 `make clean` + `prepare` +
编译最小模块（确认所有中间产物都是 clang 12 生成的），加载后**仍然崩**。

**结论：Ubuntu 的 clang 12.0.1 ≠ Android 的 clang 12.0.5（r416183b）。**

Android 的 clang 带 GKI 专用补丁（CFI 实现、`-fsanitize` 行为等），
版本号接近不等于二进制兼容。

### 唯一可行方案：用 Android 的 clang r416183b

Pandora 内核的编译记录：

```
CONFIG_CC_VERSION_TEXT="Android (7284624, based on r416183b) clang version 12.0.5"
CONFIG_CLANG_VERSION=120005
```

对应的 Android prebuilt：**`clang-r416183b`**（android12-release 分支）

WSL 是 Linux，可以直接下载这个工具链：

```sh
curl -L -o clang12.tar.gz \
  "https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/android12-release/clang-r416183b.tar.gz"
mkdir -p ~/clang12 && tar xzf clang12.tar.gz -C ~/clang12
```

然后用它重新编译：

```sh
make ARCH=arm64 CC=~/clang12/bin/clang LD=~/clang12/bin/ld.lld \
     AR=~/clang12/bin/llvm-ar NM=~/clang12/bin/llvm-nm \
     OBJCOPY=~/clang12/bin/llvm-objcopy OBJDUMP=~/clang12/bin/llvm-objdump \
     STRIP=~/clang12/bin/llvm-strip LLVM_IAS=1 \
     M=~/mod modules
```

---

## 4.5 新发现：vermagic 也不匹配（已修正，待验证）

对比 `.modinfo`：

| 模块 | vermagic |
|---|---|
| 我的 hello.ko（修正前） | `5.10.247 SMP preempt mod_unload modversions aarch64` |
| Pandora 内核 | `5.10.247-android12-9-Pandora-26w08d SMP preempt mod_unload modversions aarch64` |
| 原厂 met_gpu_api.ko | `5.10.226-android12-9-g8e1a18c8f218 SMP ...` |

**我的模块缺了 `-android12-9-Pandora-26w08d` 后缀。**

### 为什么之前以为 vermagic 检查被关闭

之前测 `met_gpu_api.ko`（vermagic `5.10.226`）在 `5.10.247` 内核上，
报的是 `disagrees about version of symbol module_layout`（CRC 错误），
**没有报 vermagic 错误**，所以推断 vermagic 检查被绕过。

但这个推断可能是错的：CRC 检查可能先于 vermagic 检查执行，
CRC 失败就提前返回，vermagic 根本没轮到检查。

### 修正方法

`VERMAGIC_STRING` 来自 `UTS_RELEASE` 宏，定义在
`include/generated/utsrelease.h`：

```sh
sed -i 's|^#define UTS_RELEASE .*|#define UTS_RELEASE "5.10.247-android12-9-Pandora-26w08d"|' \
    include/generated/utsrelease.h
```

（只改 `.config` 的 `CONFIG_LOCALVERSION` 不够，因为 `utsrelease.h`
是 `prepare` 阶段生成的，改 config 后要重新 prepare 才生效。）

修正后：

```
vermagic=5.10.247-android12-9-Pandora-26w08d SMP preempt mod_unload modversions aarch64
```

与内核完全一致。

**状态：待设备恢复后验证。**

---

## 4.6 三次绕过尝试，全部失败（2026-12-11 晚）

### 尝试 1：修正 vermagic

把 `include/generated/utsrelease.h` 改成
`#define UTS_RELEASE "5.10.247-android12-9-Pandora-26w08d"`，
vermagic 与内核完全一致。

**结果：仍然崩溃。** vermagic 不是根因。

### 尝试 2：用 Ubuntu 的 clang 12.0.1

从 focal 源下载全套 deb，完整 `make clean` + `prepare` +
编译（确认所有中间产物都是 clang 12 生成）。

**结果：仍然崩溃。** Ubuntu clang 12.0.1 ≠ Android clang 12.0.5。

### 尝试 3：给模块加假的 `__cfi_check`

思路：`cfi_init()` 用 `find_kallsyms_symbol_value(mod, "__cfi_check")`
查找，如果找到就存进 `mod->cfi_check`；随后 `cfi_module_add()` 里

```c
if (unlikely(!PAGE_ALIGNED(check))) {
    pr_warn("cfi: not using shadow for module %s\n", mod->name);
    return;      // 安全返回，跳过 shadow 表操作
}
```

所以定义一个故意不对齐的 `__cfi_check` 应该能让它安全返回。

```c
noinline void __cfi_check(void) { asm volatile("" ::: "memory"); }
```

编译后 `llvm-nm` 确认符号存在（`T __cfi_check`）。

**结果：仍然崩溃。**

### 三次失败说明什么

崩溃**不在 CFI 符号查找或 shadow 表操作**，而在后续的
**符号表遍历**：

```asm
229118: mov   w8, #0xc                    ; 12 字节步长
22911c: umaddl x19, w27, w8, x26          ; x19 = w27 * 12 + x26
229120: cmp   x26, x19
229124: b.cs  0x229168                    ; 空表则跳过
229128: add   x20, x26, #0x4
22912c: mov   x25, x20
229130: ldrsw x8, [x25]                   ; 崩：读 x26+4，而 x26 = 0
```

`x26` 是表基址（0），`w27` 是元素个数（非 0）—— **基址为空但数量非零**。

这是模块的段布局/符号表元数据与内核期望不一致导致的，
具体是哪个结构取决于 clang 生成的 ELF 布局细节。

**结论：必须用 Android 的 clang r416183b。**

---

## 5. 编译过程中解决的其他障碍（都已排除）

| 障碍 | 解法 |
|---|---|
| Makefile 拒绝含冒号的路径 | 在 WSL（Linux）里编译，天然无此问题 |
| 缺 flex / bison | `apt-get install flex bison`（用 `wsl -u root`，sudo 需要密码） |
| kconfig 无法生成 auto.conf | 手工生成（`gen-kconfig-output.py`），或装好 flex/bison 后正常 |
| `TRIM_UNUSED_KSYMS` 缺 ABI 白名单 | 关掉该选项 |
| KASAN 缺 `KASAN_SHADOW_OFFSET` | 关掉 KASAN / KCOV / UBSAN |
| GNU as 不认识 `armv8.4-a` | `LLVM_IAS=1` |
| clang 用 x86 target | `CROSS_COMPILE=aarch64-linux-gnu-` + `LLVM=1` |
| `scripts/module.lds` 缺失 | 手工用 clang 预处理 `module.lds.S` 生成 |
| `Module.symvers` 缺失 → `__versions` 为空 | 从 `Image` 提取生成（`gen-symvers.py`） |
| `Module.symvers` 格式错 | 5.10 需要 **5 个字段**（末尾有 tab 表示空 namespace） |
| `dma_map_sgtable` 未导出 | 改用 `dma_map_sg_attrs` |
| `dma_unmap_sgtable` 未导出 | 改用 `dma_unmap_sg_attrs` |
| `memfd_fcntl` 未导出 | 去掉 seal 检查 |
| `shmem_mapping` 未导出 | 改用 superblock 类型判断（`strcmp(sb->s_type->name, "tmpfs")`） |

---

## 6. 当前的完整工具链状态

| 组件 | 状态 |
|---|---|
| 内核源码 | ✅ upstream 5.10.247（与 Pandora 版本完全一致） |
| 配置 | ✅ Pandora `kernel.config`（关掉 KASAN/KCOV/UBSAN/TRIM_UNUSED_KSYMS） |
| `Module.symvers` | ✅ 从 Image 提取 14748 条真实 CRC |
| 源码修改 | ✅ 4 处（3 个未导出符号 + 1 个 superblock 判断） |
| 编译 | ✅ clang 18 成功产出 `.ko` |
| 加载 | ❌ **CFI 不兼容导致 panic** |
| 下一步 | 用 clang 12.0.5 重编 |

---

## 7. 这次失败的正面价值

1. **排除了「clang 版本无关」的猜测**。之前分析说 CFI 哈希算法跨版本稳定，
   实测证明**实际不兼容**。
2. **确认了崩溃点精确位置**（`load_module+0x2790`），不是模块逻辑错误，
   而是加载期的 CFI 登记。
3. **编译流程全部打通**，只差工具链版本。换 clang 12 后应该能直接成功。
4. **保留了完整证据**（`console-ramoops-0` 已存档），换工具链后如果还崩，
   可以对比崩溃位置判断是否是别的原因。
