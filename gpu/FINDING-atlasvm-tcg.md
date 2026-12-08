# AtlasVM 的 TCG 优化是怎么做的（APK 逆向分析）

> 2026-12-08。分析对象：群里发的 `AtlasVM.apk`（106 MB）。
> 方法：解包 → 提取 `assets/qemu-arm64-static.zip` → 分析二进制 + dex 字符串。

---

## 一句话结论

**没有深度改 TCG 核心。** 主要是 **4 个上游就有的参数** + **1 个自己加的小补丁（TLB 初始大小）** + **构建策略（glibc、裁剪）**。

群里说的「六个补丁」「8 个补丁」，从二进制看改动面很小。

---

## 他们实际用的启动参数

从 `classes3.dex` 提取到的原始字符串：

```
tcg,thread=multi,split-wx=off,tlb-initial-entries=1024
,tb-size=
TCG tb-size
```

拼起来就是：

```
-accel tcg,thread=multi,split-wx=off,tlb-initial-entries=1024,tb-size=<N>
```

其余参数（同样从 dex 提取）：

```
-machine  -device  -cpu  -smp  -m  -display  -vga  -global
-netdev user,id=net0
-audiodev  -monitor  -name  -boot  -pidfile  -daemonize
```

启动脚本（`qemu-dbus-start.sh`）里的磁盘参数：

```
-drive file=...,format=...,if=none,id=disk0,cache=unsafe
-device ide-hd,drive=disk0,bus=ide.0
-display dbus,addr=<bus>,audiodev=audio0
```

**`cache=unsafe`** —— 这就是群里说的「群主的 tcg 对磁盘的提升还是蛮大的」。

---

## 逐项拆解

### ① `thread=multi` —— 上游，免费

MTTCG 多线程 TCG。x86 guest 在 ARM64 上默认就是 multi。

### ② `split-wx=off` —— 上游选项，默认是 on

**这是最有价值的一条。** QEMU 9.0 起默认 `split-wx=on`（W^X 安全加固）：
翻译块写入和执行的页权限分离，每次在「写 TB」和「执行 TB」之间切换都要 `mprotect`。

关掉后省掉大量 mprotect 系统调用。**在手机上这个开销尤其明显**，因为每次 mprotect 都会触发 TLB shootdown。

我们本地 QEMU 11.1.2 确认有这个选项：

```
accel/tcg/tcg-all.c:279:  object_class_property_add_bool(oc, "split-wx", ...)
```

**→ 我们可以立刻用，不用改代码。**

### ③ `tb-size=<N>` —— 上游，免费

TB（翻译块）缓存大小，默认 32 MiB。调大能减少 TB 淘汰重翻译。

### ④ `tlb-initial-entries=1024` —— **他们自己的补丁**

这条 **不在** QEMU 上游（master 的 `tcg_init()` 签名是
`tcg_init(tb_size, splitwx, max_threads)`，没有这个参数）。

对照我们本地 QEMU 11.1.2：

```c
/* accel/tcg/tlb-bounds.h */
#define CPU_TLB_DYN_MIN_BITS     6
#define CPU_TLB_DYN_MAX_BITS     (32 - TARGET_PAGE_BITS)   /* x86 4KB 页 → 20 位 = 1M 条 */
#define CPU_TLB_DYN_DEFAULT_BITS 8                          /* 初始 256 条 */

/* accel/tcg/cputlb.c: tlb_mmu_init() */
size_t n_entries = 1 << CPU_TLB_DYN_DEFAULT_BITS;   /* 256 */
```

而 `tlb_mmu_resize_locked()` 的扩容逻辑是：使用率 >70% 就翻倍。

所以上游的行为是：**256 → 512 → 1024 → …** 逐步爬坡，每次翻倍都要 flush 一次 TLB。

他们的补丁：**初始就给 1024**（10 位，4 倍），跳过两次扩容 + 两次 flush。

对 x86 guest 这种内存访问密集的场景，启动阶段和每次 TLB 全刷之后都能省一笔。
这也解释了为什么群里说「对磁盘的提升还是蛮大的」—— 磁盘 I/O 走 DMA/MMIO 路径，
TLB 命中率对它有直接影响。

**→ 补丁很小（约 30 行），值得移植。**

### ⑤ glibc 构建，不是 bionic

`lib/` 目录里有：

```
lib/libc.so.6            2232616
lib/ld-linux-aarch64.so.1 240680
lib/libstdc++.so.6      23455408
```

而 `qemu-launcher`（597 KB）是个动态链接器包装：
字符串里有 `--library-path`、`-linux-aarch64`、`-linux-gnu-glibc`、`-call-libc-early-init`。

**所以他们是「glibc 版 QEMU + 自带 ld.so 和 libc」跑在 Android 上**，
不是像我们这样用 NDK 编译 bionic 版。

好处：可以直接用 Debian/Ubuntu 的标准依赖（libgbm、libvirglrenderer、libdrm），
不用为 bionic 一个个打补丁。

### ⑥ 裁剪

群里原话：「altasvm只保留了tcg和要用的东西」。

从包里看确实只有 `qemu-system-x86_64` + `qemu-system-i386`，
没有 aarch64/arm/riscv 等目标，没有 KVM 相关代码路径。

### ⑦ 图形：和我们完全不同的路线

```
- display dbus,addr=<unix socket>,audiodev=audio0
```

用 QEMU 的 **dbus 显示后端**，配合自带的 `dbus-daemon-android`，
把画面通过 D-Bus 转发给 Android App 合成。

Vulkan 用的是 **Turnip（Adreno）**，不是 Mali：

```
icd/turnip.json → libvulkan_freedreno.so (16.8 MB), api_version 1.4.363
```

DXVK 全家桶（host 侧 .so）：

```
libdxvk_d3d8.so.0   2442584
libdxvk_d3d9.so.0   7267504
libdxvk_d3d10core.so.0 1496424
libdxvk_d3d11.so.0  8409272
libdxvk_dxgi.so.0   5575696
```

### ⑧ 自带 libgbm.so.1（68 KB）

`libgbm.so.1` 是 QEMU 的 **NEEDED 依赖**，说明他们的 QEMU 是 **`CONFIG_GBM=y`** 编译的。

这个 .so 就是标准 Mesa gbm 的 Debian aarch64 构建：

```
GBM_BACKEND / GBM_BACKENDS_PATH / GBM_DRIVERS_PATH
/usr/lib/aarch64-linux-gnu/gbm
drmGetDevice2 / libdrm.so.2 / wl_buffer_interface
```

**这对我们有直接参考价值** —— 说明 Android 上可以走 QEMU 的 CONFIG_GBM 路径，
不一定非要像我们那样改 `ui/egl-helpers.c` 加 Android 分支。

---

## QEMU 版本对比

| | 版本 |
|---|---|
| 他们 | `11.1.93 (v11.2.0-rc2-93-gfd780d5d30)` |
| 我们 | `11.1.2` |

他们比我们新 93 个提交（11.2-rc2 之后）。

---

## 我们能直接拿走的三条

### 立刻可用（改参数就行）

```bash
-accel tcg,thread=multi,split-wx=off,tb-size=256
```

`split-wx=off` 是最大的一笔，不用改代码。

### 值得移植（约 30 行补丁）

`tlb-initial-entries` 参数。做法：

1. `TCGState` 加一个 `unsigned tlb_initial_entries` 属性
2. `tcg_init()` 多传一个参数
3. `tlb_mmu_init()` 用它替代 `1 << CPU_TLB_DYN_DEFAULT_BITS`
4. 记得 clamp 到 `[1<<MIN_BITS, 1<<MAX_BITS]`

### 思路参考

`libgbm.so.1` shim + `CONFIG_GBM=y` —— 这是我们解决 `EGL is not supported on this platform`
的另一条路（我们目前走的是给 `ui/egl-helpers.c` 加 Android 分支）。

---

## 但要认清路线差异

| | AtlasVM | 我们的目标 |
|---|---|---|
| Guest | x86 (Windows) | **ARM64 (Windows)** |
| 加速 | TCG 纯模拟 | **KVM 硬件虚拟化** |
| GPU | Turnip (Adreno) | **Mali-G610 + venus** |
| 显示 | dbus 转发 | virtio-gpu-gl + venus |
| 构建 | glibc + 自带 ld.so | NDK / bionic |

**TCG 优化对我们只有参考意义** —— 我们的主线是 KVM。
真正卡我们的是：
- KVM 的 SVE 缺陷（内核侧，见 FINDING-kvm-sve.md）
- virglrenderer 的 vrend 需要 EGL（见 FINDING-guest-boot.md）

不过 `split-wx=off` 这类参数在 KVM 不生效（不走 TCG），
所以如果最终只能用 TCG，这套参数就有用了。
