# Pandora 内核包分析：拿到了什么、能做什么

> 对象：`Kernel-Pandora-5.10-26w08d-120358.zip`（20,463,906 B）
> 2026-12-11。这是解决 `CONFIG_UDMABUF` 问题的关键材料。

---

## 1. 包结构

**这是 AnyKernel3 刷机包，不是源码包。**

| 文件 | 大小 | 用途 |
|---|---|---|
| `Image.gz` | 16,562,640 | 编译好的 ARM64 内核镜像 |
| `anykernel.sh` | 3,819 | AnyKernel3 刷机脚本 |
| `magisk.zip` | 661,612 | Magisk（root 方案） |
| `tools/magiskboot` | 754,944 | 解包/重打包 boot.img |
| `tools/ak3-core.sh` | 34,050 | AnyKernel3 核心逻辑 |
| `tools/magiskpolicy` | 19,948 | SELinux 策略工具 |
| `tools/busybox` | 1,710,600 | 工具集 |
| `tools/httools_static` | 742,144 | 高通/联发科工具 |
| `tools/lptools_static` | 618,664 | 分区工具（logical partitions） |
| `tools/snapshotupdater_static` | 2,235,040 | 快照更新 |
| `tools/fec` | 131,424 | 前向纠错（A/B 分区） |

---

## 2. 从镜像里挖到的确定信息

### 2.1 内核版本串 —— 与设备完全一致

解压 `Image.gz`（39,282,760 B），在里面搜到：

```
5.10.247-android12-9-Pandora-26w08d
```

与设备 `uname -a` 报的**一模一样**。

**结论：这个 `Image.gz` 就是设备当前运行的那个内核。**

### 2.2 anykernel.sh 的版本门槛

```sh
check_linux_version() {
    version_good=$(uname -r | awk '{
      split($0, version, /[.-]/);
      if (version[1] != 5) print "N";
      else if (version[2] != 10) print "N";
      else if (version[3] < 198) print "N";
      else print "Y";
```

要求 **5.10.198 以上**，与 5.10.247 相符。

其他关键属性：

```sh
kernel.string=Pandora kernel by Pandora Team
do.devicecheck=0          # 不检查机型（通刷）
do.modules=0              # 不刷模块
supported.versions=14 - 2147483647    # Android 14 及以上
BLOCK="/dev/block/by-name/boot"
NO_VBMETA_PARTITION_PATCH=1
```

**注意 `do.devicecheck=0` 和 `supported.versions=14+`** ——
说明这是通刷包，对 Android 14+ 的 MT6895 机型都适用。

### 2.3 内嵌配置不是实际构建配置

镜像里有 `IKCFG_ST`（偏移 21,119,520）→ gzip 流 → 6710 行配置。
但解出来的头部是：

```
# Linux/arm64 5.10.101 Kernel Configuration
CONFIG_CC_VERSION_TEXT="... clang version 12.0.5 ..."
# CONFIG_DRM_VIRTIO_GPU is not set
# CONFIG_VIRTIO_PCI is not set
```

**这份配置与镜像本身矛盾**：

- 配置说 5.10.101，镜像里是 5.10.247
- 配置说 `DRM_VIRTIO_GPU` 关闭，但设备上明明能枚举 `Virtio-GPU Venus`

**结论：内嵌的这份是 GKI 基线配置，不是 Pandora 的实际构建配置。**
（很多 Android 内核会内嵌 GKI 的 `gki_defconfig` 作为参考，实际构建用的是
`vendor/xxx.config` fragment 叠加后的结果，而那份没有内嵌。）

所以**不能拿这份配置去重编** —— 会编出一个没有 virtio-gpu 的内核。

### 2.4 符号已剥离

在镜像里搜符号：

```
udmabuf                    -> 未找到
UDMABUF                    -> 未找到
virtio_gpu_getparam        -> 未找到
VIRTGPU_PARAM              -> 未找到
shmem_read_mapping_page    -> 找到（34,331,740）
```

镜像被 strip 过，函数名搜不到。`shmem_read_mapping_page` 能搜到是因为它在
导出符号表（`__ksymtab_strings`）里 —— **这反而是个好消息**：
说明这个符号是导出的，模块可以引用它。

---

## 3. 这个包能做什么、不能做什么

### 能做

| 用途 | 说明 |
|---|---|
| **提供刷入路径** | `anykernel.sh` + `magiskboot` 是完整可用的 AnyKernel3 流程，改好的内核可以直接套这个壳刷入 |
| **确认内核身份** | 确认设备跑的就是这个版本，版本串可用于伪造 vermagic |
| **提供参考配置片段** | 内嵌配置虽不完整，但能看出基线用了哪些选项 |
| **作为回退包** | 刷坏了可以再刷这个包回到原状 —— **这是最重要的用途** |

### 不能做

| 限制 | 原因 |
|---|---|
| 不能改 `CONFIG_UDMABUF` | 没有源码，改不了配置 |
| 不能提取 `Module.symvers` | 不是源码树，镜像已 strip |
| 不能用于重编 | 内嵌配置是 GKI 基线，不是实际构建配置 |

---

## 4. 对 CONFIG_UDMABUF 问题的影响

### 4.1 模块路线（编 udmabuf.ko）—— 被 MODVERSIONS 挡住

从内嵌配置读到（虽然不完整，但 `MODVERSIONS` 这类核心选项通常是准的）：

```
CONFIG_MODVERSIONS=y
# CONFIG_MODULE_SIG is not set
```

**`MODVERSIONS=y` 意味着模块的符号 CRC 必须与内核的 `Module.symvers` 完全一致。**
没有源码树就拿不到 `Module.symvers`，所以编个 `.ko` 直接 `insmod` **走不通**。

（除非能找到这套内核的 `Module.symvers`。有些内核发布者会一起放出。）

### 4.2 换内核路线 —— 仍然可行，但需要真源码

既然这个包证明了「Pandora 内核确实存在、版本 5.10.247」，
那么找到它的源码树就是唯一的路。

**可用的线索**：

| 线索 | 值 |
|---|---|
| 版本串 | `5.10.247-android12-9-Pandora-26w08d` |
| 构建者 | `build-user@Pandora` |
| 团队 | Pandora Team（`kernel.string` 里写的） |
| 编译器 | Pandora clang 18.1.8（从设备 `/proc/version` 读到） |
| 刷机包名 | `Kernel-Pandora-5.10-26w08d-120358` |

**下一步应该找 Pandora Team 的源码仓库**，而不是继续在 XagaForge 里翻。

### 4.3 第三条路：改这份配置的 fragment

如果拿不到源码，还有一个折中：

1. 用 XagaForge 的 5.10 树作为代码基座
2. 把这份内嵌配置作为参考，**手工补齐** virtgpu blob 支持相关的 fragment
3. 风险：要改的代码不少（`virtgpu_drm.h` 加参数定义、
   `virtgpu_ioctl.c` 加 case、可能还要 backport 整个 blob 支持）

**这条路工作量大且容易出错，作为最后手段。**

---

## 5. 立即可做的一件事：把这个包作为回退基线

不管后面走哪条路，**先确认这个包能刷回去**是最重要的。

```sh
# 用 AnyKernel3 的方式刷（需要 root 或 TWRP）
adb push Kernel-Pandora-5.10-26w08d-120358.zip /sdcard/
# 然后在 Magisk app 里「从本地安装」选这个 zip，
# 或 TWRP 里直接刷
```

**在动任何内核之前，必须先验证这个包能正常刷入并开机。**
这是唯一的回退保障。

---

## 6. 保存的文件

| 路径 | 说明 |
|---|---|
| `pandora-kernel/Image.gz` | 原始镜像（16.5 MB） |
| `pandora-kernel/Image` | 解压后（39.3 MB） |
| `pandora-kernel/kernel.config` | 内嵌配置（6710 行，**GKI 基线，非实际构建配置**） |
| `pandora-kernel/anykernel.sh` | 刷机脚本 |

---

## 7. 需要向用户确认的事

1. **这个包是从哪里拿到的？** 如果是 Telegram 频道，那里通常也会放源码链接或仓库地址。
2. **有没有配套的源码包？** 有些发布者会同时放 `Kernel-Pandora-5.10-26w08d-src.tar.gz` 之类。
3. **这个包刷过吗？** 确认它能正常刷入开机，作为回退基线。
