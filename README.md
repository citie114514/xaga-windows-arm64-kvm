# 在 Android 手机上跑 Windows 11 ARM64 —— 用真正的 KVM 硬件加速

[**中文**](README.md) | [English](README.en.md)

> Redmi Note 11T Pro+ / **Redmi K50i**（MT6895 / Dimensity 8100）实测通过。
> 同 SoC 家族的 **Redmi Note 11T Pro / POCO X4 GT**（代号 `xaga`）原理完全相同，但固件不同，
> 需要各自的 profile。
> ⚠️ **跨基座补丁虽然实测能启动，但不推荐** —— 代价与同基座一样（见下方「硬件解码失效」），
> 而且变量更多。**能用同基座就用同基座。**
> **不用刷机、不用换系统、留在 Android 里就能玩虚拟机。**

> ## GPU 3D 加速：已跑通（virgl/vrend + Mali GLES）
>
> guest 里 `GL_RENDERER = virgl (Mali-G610 MC6)`，GLES 3.1，
> glmark2 412 分，A/B 对照比软渲染快 25–100 倍，有可视桌面 + VNC 截图。
>
> **关键认知修正**：Mali 设备的正确路线是 **vrend + GLES**，不是 venus + Vulkan。
> venus 需要 Mali 提供 GPU 可导入的 buffer，而原厂驱动三条路全堵
> （不能导出 dma_buf / OPAQUE 要 minigbm / gralloc 缓冲导入被拒）。
> 社区所谓「Mali 改版」走的正是 GL 这条路。
>
> → [gpu/FINDING-virgl-vrend-works.md](gpu/FINDING-virgl-vrend-works.md)

---

> # 定位说明：KVM 与编解码可以两全（2026-10-08 更新）
>
> 开 KVM 的裸代价是 **硬件视频编解码失效**（VCP 握手依赖 EL2/安全世界链，已实测）：
>
> | | 刷之前 | 刷 NoGZ 后（裸）| + vendor_boot 补丁后 | 刷回原厂后 |
> |---|---|---|---|---|
> | Moonlight 串流 | ✅ | ❌ **无响应** | ⚠️ 可用（软编）| ✅ |
> | UU 远程 | ✅ | ❌ **用不了** | ⚠️ 可用（软编）| ✅ |
> | QQ 聊天图片 | ✅ | ❌ **不显示** | ✅ 恢复 | ✅ |
> | **录屏 / 相机录像** | ✅ | ❌ **0 字节** | ✅ **恢复**（软编）| ✅ |
> | **/dev/kvm** | ❌ | ✅ | ✅ **仍在** | ❌ |
>
> **解法（已完整实测）**：再刷一个 vendor_boot 软编回退补丁（改 dtb 2 字节）→
> mtk 硬编解绑 → 框架回退软编 → **KVM 和录屏/串流/图片同时可用** ✓
> → [docs/07-vendor-boot-swcodec.md](docs/07-vendor-boot-swcodec.md)
>
> **剩余代价**：编解码走软编，CPU 占用更高——1080p 无碍 ✓，4K/高帧率可能卡 ⚠️，
> 串流延迟高于真硬编。功能可用性完全恢复 ✓
>
> **机理**（两层，实测确认）：
> ① VCP 握手依赖 EL2/安全世界链 → 内核抬到 EL2 后断裂 → 硬编全废（NoGZ 固有代价，与基座无关）
> ② 软编是否可用**取决于 ROM 批次**：早期在 pearl(A15) ROM 上测得 mediaswcodec 缺符号 →
>    曾误推为普遍规律；2026-10-08 在 dali(A16) ROM 上复测**软编正常** ✗→✓
>
> **回到纯日用**：刷回原厂 tee + 原厂 vendor_boot + 重启 → 全部恢复 ✓
>
> 完整实测与回退方法：[docs/05-gotchas.md 第 13 条](docs/05-gotchas.md)
>
![Windows 11 ARM64 桌面](images/final-1080.png)

**实机证据**：Windows 11 ARM64 里 CPU-Z 看到的就是虚拟化的 `virt-10.0`，系统信息直接显示 **KVM Virtual Machine**：

| CPU-Z Bench（虚拟机内跑分） | 系统信息（KVM Virtual Machine） |
|---|---|
| ![CPU-Z Bench](images/cpu-z-bench.png) | ![关于本机](images/about-kvm-vm.png) |

> 单核 247 / 多核 709（4 vCPU，对比参考骁龙 860）；处理器显示 `virt-10.0 @ 2.36 GHz`，
> 设备型号 **KVM Virtual Machine** —— KVM 硬件加速真实生效的直接证据。

---

## ⚠️ 开始之前必须知道的**三**件事

### 1. 需要 Root（不可绕过）

要让 Android 上的 QEMU 用 **KVM** 硬件加速，必须替换设备 `tee` 分区里跑在 EL2 的 ATF 固件。
这需要：

- ✅ **Bootloader 已解锁**
- ✅ **已 Root**（KernelSU / Magisk，且给 adb shell 授权）
- ✅ PC 上有 **adb** 和 **Python 3.10+**（发行版已自带 adb，系统没装也能用；
  自己装的话记得把 platform-tools 目录**加入环境变量 PATH**，否则脚本找不到 adb）

> **没有 Root 就没有 KVM。** 网上那种"免 Root 跑虚拟机"的方案用的是 **TCG（纯软件模拟）** ——
> 速度大概是 KVM 的 **1/10 ~ 1/50**，装个系统要几小时，日常根本没法用。
> **本项目只做 KVM 路线，不做 TCG。**

### 2. 会改动设备信任链

替换 ATF 属于**修改启动链**的操作。虽然本项目全程实机验证成功，但你必须知道：

- **务必先备份原厂 `tee_a`**（一键脚本会强制备份，没备份就中止）
- **只改 `tee_a`，`tee_b` 保持原厂** —— 切到 B 槽就回到没 KVM 的状态，是天然兜底
- **不要用 SP Flash 深刷 `tee`**（会把 BL 重新锁上，后续 fastboot 就不方便了）
- **一切后果自负**

### 3. ⭐ 试 `tee` 之前，先把【工程 preloader】刷上 —— 这是唯一的免授权救砖路径

**这一点比备份还重要** ✗：

```
原厂 preloader ⇒ EDL 需要小米售后账号授权 ✗
              ⇒ tee 刷错、设备起不来时，你没有免授权的救援通道 ✗

工程 preloader ⇒ usbdl_verify_da 的返回值被直接丢弃
              ⇒ SLA / DAA 校验形同虚设
              ⇒ 可以用 SP Flash / mtkclient【免账号】写入 ✓
              ⇒ 这才是“刷坏了还能救”的前提 ✓
```

**刷工程 preloader（fastboot 即可，比刷 tee 简单得多）**：

```bash
fastboot flash preloader1 preloader_xaga.bin
fastboot flash preloader2 preloader_xaga.bin
fastboot reboot
```

（本机 by-name 里对应 `preloader_raw_a` / `preloader_raw_b`）

> ⚠️ **工程 preloader 只让“写入”免授权，不会关掉“启动时的镜像校验”** ✗
> `sbc_en` 仍然从 eFuse 读、实测值仍然是 **1**，ATF 每个启动都还在被校验 ✓
> 所以**改了 ATF 就必须签名**这一点不变 —— 详见 [docs/05](docs/05-gotchas.md) 与
> [appendix-atf-reverse](docs/appendix-atf-reverse.md)

**→ 推荐的完整顺序**：

```
① 确认可以刷入工程 preloader（手里有文件 + 能用 fastboot / SP Flash）
② 刷入工程 preloader 并验证能正常开机
③ 备份 tee_a / tee_b / lk_a / lk_b / preloader_raw_a / seccfg
④ 再用本项目的成品 tee 去试
```

### 3.1 先查一下：你设备上跑的**已经是**工程 preloader 了吗？

**很可能已经是了** ✓ —— 先比较哈希，别白刷：

```bash
adb shell su -c 'dd if=/dev/block/by-name/preloader_raw_a bs=4096 2>/dev/null | sha256sum'
```

| 结果 | 含义 | 下一步 |
|---|---|---|
| `056ed47a97391139fd3553575a276afbaaa110c103bcf04c97cdc106f1fa68d1` | **就是这份已流出的工程版** ✓ | **什么都不用刷** ✓ 已处于可免授权救援状态 |
| 其他哈希 | 别的构建（可能是未动过的原厂）| 需先拿到对应的工程 preloader 再刷 |

> 本项目实机实测：一台设备的 `preloader_raw_a`、用户提供的文件、PC 上的备份
> **三者哈希完全相同**（`056ed47a…`），即该设备本来就在跑工程版 ✓
> —— **直接 `dd` 提出来就是那份文件**，不需要另找。

**零风险确认法**：进 EDL，用**未签名 DA** 只读一下（如 `mtkclient r seccfg`）——
要求 `.auth` 文件 = 原厂 ✗；不要求 = 工程版 ✓

---

## 这条路线适合谁

| 你的情况 | 建议 |
|---|---|
| **想留在 Android**，只是想跑个 Windows/ARM Linux 虚拟机 | ✅ **就是本项目** —— 见[快速开始](#快速开始) |
| 想折腾**主线 Linux + KDE**（和 [kde-yyds](https://space.bilibili.com/2008726064) 那个视频一样） | 见 [docs/06-mainline.md](docs/06-mainline.md)（同机主线已相当完整） |
| 没有 Root | ❌ 本项目帮不了你（TCG 方案不在讨论范围内） |
| 不是 MT6895 设备 | ⚠️ 原理通用，但 `tee` 补丁需要你机型的 TEE/LK 配对（见 [docs/02](docs/02-build-and-sign.md)） |

---

## 原理一句话

MTK 设备上 `/dev/kvm` 不存在，是因为 **EL2 被 MediaTek 的 GenieZone(GZ) 固件占着**。
把 `tee_a` 里跑在 EL2 的那段 **ATF** 换成 **NoGZ 补丁版**（并过 MTK 签名校验），
EL2 就交给 Linux 了 → `/dev/kvm` 出现 → QEMU 能用 KVM。

```mermaid
graph LR
    A["tee_a 分区"] --> B["atf 成员<br/>跑在 EL2"]
    B -->|"换成 NoGZ 补丁版"| C["pwnage 签名<br/>过 MTK 证书校验"]
    C -->|"dd 刷入"| D["SBC 校验通过"]
    D --> E["/dev/kvm 出现"]
    E --> F["QEMU + KVM<br/>跑 Windows 11 ARM64"]
```

**为什么必须签名**：本机实测 `sbc_en = 1`（Secure Boot 开着，值来自 eFuse OTP，改不了），
每个启动都会对 ATF 做证书链校验。所以改过的 ATF **必须用 [pwnage24mtk](https://github.com/kasnria001/pwnage24mtk)
的证书解析漏洞签名**才能被接受。详见 [docs/01](docs/01-enable-kvm.md) 和 [docs/02](docs/02-build-and-sign.md)。

---

## 🎁 不想自己构建？直接用成品

仓库里放了**已经构建并签名好**的 `tee` 镜像，可以直接刷 —— 其中包括**已实机验证成功的示例**：

| 文件 | 适配基座（你的 `tee_a`） | 实机验证 |
|---|---|---|
| [`tee/tee_nogz_rk_5M.img`](tee/tee_nogz_rk_5M.img) | `f8f286f1…`（原厂） | ✅ **已成功**（跨 Android 15 → 16 两次确认）|
| [`tee/tee_nogz_shuilanA15_5M.img`](tee/tee_nogz_shuilanA15_5M.img) | `a91f5ded…`（刷 ROM 后） | ✅ **已成功**（2026-10-06 实测）|

**刷之前先跑自检**，它会直接告诉你该用哪个（还是需要自己构建）：

```bash
bash tee/verify.sh                 # 自动检测已连接设备
bash tee/verify.sh <serial>        # 指定设备
```

自检会打印你设备的 `tee_a` / `tee_b`，并区分三种状态：**未打补丁 / 已打补丁 / 需要自行构建**。

> ⚠️ **补丁是按 `tee` 基座构建的** —— 推荐用同基座的（更保守、变量更少）。
> **跨基座也实测能启动** ✓（2026-10-07），但**不推荐**：
> 变量更多，而且硬件解码失效的代价一样存在（见第 13 条）。
> 实在要用就记得**先备份**、**给它 3 分钟**。
>
> ⚠️ **刷完补丁后开机，第二屏会卡约 1~2 分钟**才进系统 —— 这是正常的，
> **不是变砖，等着就好**。千万不要急着进 fastboot，那会打断启动。
>
> 💡 **这段延迟的来源已定位到 `vendor_boot`（2026-10-18 同机对照实测）**：
> 刷了 [vendor_boot 软编回退补丁](docs/07-vendor-boot-swcodec.md) 之后，第二屏等待明显缩短甚至消失；
> 把 `vendor_boot` 刷回原厂，等待又回来了。
> 推测是 venc/vdec 驱动 probe 时等 VCP 响应超时，驱动不绑定就不必等了。
> 但**判断规则不变：卡第二屏 + adb 可见 = 等 3 分钟再说**。
>
> ⚠️ **刷了会不会影响日用应用检测（银行 App / Play Integrity / DRM）？实测答案：不会** ——
> 补丁只改 EL2 归属，不碰 TEE。完整实测数据、基座对照表与回退方法见 [`tee/README.md`](tee/README.md)。

---

## 快速开始

### 第 1 步：开启 KVM

#### 方式 A（推荐）：下载发行版压缩包，跑一个脚本

[![Release](https://img.shields.io/github/v/release/citie114514/xaga-windows-arm64-kvm?label=%E4%B8%8B%E8%BD%BD%E5%8F%91%E8%A1%8C%E7%89%88)](https://github.com/citie114514/xaga-windows-arm64-kvm/releases/latest)

到 [Releases](https://github.com/citie114514/xaga-windows-arm64-kvm/releases/latest) 下载 `xaga-kvm-release-*.zip`，解压后：

- 双击 **`start-kvm.bat`**（或手动 `cd scripts; .\run-oneclick.ps1`）

包内已含全部工具（补丁工具、签名工具、成品 tee、vendor_boot、配对 lk、profiles，
以及 **adb/fastboot**），**不需要 clone 任何仓库、也不要求系统预先装好 adb**。
查找顺序是：系统已安装的 adb（常见路径 + PATH）→ 都没有才用包里自带的那份。
如果你的 adb 放在别处，把整个 `platform-tools` 目录放到 `scripts` 里面或发行版根目录，也会被识别。脚本会自动：校验结构 → 检查 Python → 首次建 venv 装依赖
→ 确保上游补丁 → 备份六分区 → dump → 构建 NoGZ → 签名（2× VALID）→ 裁剪 → 刷入 tee_a
→ 回读校验 → 提示刷 vendor_boot。

```powershell
.\run-oneclick.ps1 -DryRun          # 只构建校验，不刷
.\run-oneclick.ps1 -Yes             # 全自动（录屏用）
.\run-oneclick.ps1 -SkipVendorBoot  # 不刷 vendor_boot
```

> 发行版里的 `README-发行版.md` 有中英日俄四语的使用说明与排错。

#### 方式 B：从源码跑（开发者 / 想改脚本）

> 这条路要自己 clone 三个仓库、手动建 venv。只想刷机的用方式 A 即可。

```powershell
# 准备两个工具（都要单独下载）
git clone https://github.com/MT6895-Mainline/mtk-mod-tee-nogz   D:\mtk-mod-tee-nogz
git clone https://github.com/kasnria001/pwnage24mtk             D:\pwnage24mtk

# 装 mtk-mod-tee-nogz 的依赖
cd D:\mtk-mod-tee-nogz
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt

# 克隆本项目（一键脚本就在里面）
git clone https://github.com/citie114514/xaga-windows-arm64-kvm  D:\xaga-kvm

# 一键跑完：环境检查 → 备份 → dump → 构建 → 签名 → 校验 → 刷入 → 验证提示
# （首次运行会自动给 mtk-mod-tee-nogz 打两个必要补丁：sign_all_flag 定义 + xagapro profile）
cd D:\xaga-kvm\scripts
.\kvm-oneclick.ps1 -Profile xagapro -TeeFixRepo D:\mtk-mod-tee-nogz -PwnageDir D:\pwnage24mtk
```

> ⚠️ **-Profile 必须用 `xagapro`**（Note 11T Pro / Pro+ 的 `f8f286f1…` 原厂基座批次）——
> 上游的 `xaga` profile 是另一批固件（`bd4b13a7…`），哈希校验对不上会直接中止。
> 不确定自己是不是这批？先看 `tee_a` 哈希（脚本自检会打印），`f8f286f1` 开头就用 `xagapro`。
>
> ⚠️ **升过 Android 16 的设备注意**：OTA 会换掉 `lk_a`（`8cbaa2e8…` → `a17d87c6…`）。
> 补丁在实机上照样工作 ✓，但构建工具的离线回归需要与 tee 配对的那支 lk ——
> 一键脚本会自动在 `lk-archive/` 里找配对备份；找不到时会给出明确指引
> （可改用 [`flash-tee.ps1`](#) 直接刷成品，不需要构建）。

脚本会做这些事，**每一步都有输出和校验**：

```
[1] 环境自检        adb / python / 设备 / BL 解锁 / root
[2] 只读侦察        机型、分区、/dev/kvm 现状、从 expdb 读 sbc_en
[3] 备份原厂分区     tee_a / tee_b / lk_a / lk_b / preloader_raw_a / seccfg → PC
[4] dump 出料        从设备 dump TEE/LK/preloader（保证哈希匹配）
[5] 构建 + 签名      调 mtk-mod-tee-nogz（自动检测 new/legacy 模式）
[6] 校验             要求 2× Result: VALID；裁掉尾部零填充到分区大小
[7] 刷入 tee_a       dd + 回读 sha256 比对
[8] 提示重启验证     /dev/kvm、[SBC] image atf header auth pass
```

**只想先看看结果不刷机**：加 `-DryRun` —— 会一路做到第 6 步并把待刷镜像留在磁盘上。

刷完重启，验证：

```bash
adb shell su -c 'ls -l /dev/kvm'
adb shell su -c 'cat /proc/misc | grep kvm'
```

> ### ⚠️ 刷完补丁后开机**会在第二屏卡 1~2 分钟**才进系统 —— 这不是变砖
>
> 刷完补丁后的**最初几次**开机都会停在**开机第二屏**（logo2 / 转圈），
> **1~2 分钟没有任何动静** ✗ —— 看起来完全像「卡二 / 变砖」。
> 💡 **刷了 [vendor_boot 软编补丁](docs/07-vendor-boot-swcodec.md) 之后这段等待会明显变短**
> （刷回原厂又变慢，同机对照实测），但**第一次刷完时请按 2 分钟预期**，不要心存侥幸。
>
> **千万不要**在这时按「音量下 + 电源」进 fastboot ✗ —— **那会打断启动**，
> 把一个本来能好的开机变成真的进不了系统 ✗。**等 3 分钟** ✓
>
> 怎么区分「正常慢」和「真失败」：**停在第二屏 + adb 能看到设备 = 正常，等** ✓；
> **停在第一屏，或黑屏后自动进 fastboot = 真失败** ✗。详见 [docs/05](docs/05-gotchas.md) 第 12 条。

### 第 2 步：做一个 Windows 11 ARM64 磁盘（一键脚本）

不用装虚拟机、不用在 VM 里跑安装程序 —— 全程命令行直接从 ISO 做出可引导的 VHDX：

```powershell
# 抽 virtio ARM64 驱动（需要 7-Zip）
.\extract-virtio.ps1 -Iso D:\virtio-win.iso -OutDir .\virtio-arm64-w11

# 从 Windows 11 ARM64 ISO 直接做盘
# （管理员 PowerShell）
.\build-windows-vhdx.ps1 -Iso D:\Win11_ARM64.iso -DriversDir .\virtio-arm64-w11
```

脚本自动完成：分区 → `dism /Apply-Image /Compact:ON` → **`bcdboot` 写引导** → **注入驱动** → 校验 `bootmgfw.efi` 是 ARM64。

> ⚠️ 这一步最容易踩的坑：Dism++ 之类工具释放出来的盘 **ESP 是空的**，必须自己 `bcdboot`，否则开机找不到可引导设备。

#### 2026-12-16 实测补充：**引导必须用 `bcdboot` / Windows 原生生成的 BCD，不要手改 ISO 模板**

这一条是踩过 `0xC0000098` 之后确认的。症状是 specialize 阶段弹
「Windows 安装程序无法将 Windows 配置为此计算机的硬件上运行」，`Panther\setuperr.log` 里：

```
SYSPRP BCD: File is not system store. File: \Device\HarddiskVolume1\EFI\Microsoft\Boot\BCD Status: 0
SYSPRP Sysprep_Specialize_Bcd: There was an error opening the system store. Status=[0xC0000098]
```

**根因是 BCD 不完整**，不是 TPM / Secure Boot / SAM / SID。硬对照（同一台机、同样 QEMU 参数）：

| 项 | 失败那次 | 成功那次 |
|---|---|---|
| `ESP\EFI\Microsoft\Boot\BCD` | 20,480 B | **24,576 B + BCD.LOG/LOG1/LOG2 + BOOTSTAT.DAT** |
| BCD 对象数 | **8（= ISO 模板原样）** | **10+** |
| `{bootmgr}` 的 Elements | 缺 `11000001`(device)、`12000002`(path) | **两者齐全** |
| 默认项 | Windows Setup / ramdisk（要 `boot.wim`） | **`"Windows 11"` → `\Windows\system32\winload.efi`** |

失败那次的 BCD 是用 `hivexsh` 把 ISO 里的模板改出来的「类 bcdboot」产物 —— 结构对不上，
`Sysprep_Online_Specialize_Bcd` 打开时判定「不是 system store」。
换成 Windows 自己生成的那份（`dism`+`bcdboot` 或 Dism++ 释放出来的）后，
specialize 一次通过，完整走完 OOBE。

```bash
# 正确姿势（WinPE 里）
diskpart → select partition 1 → assign letter=S
           select partition 3 → assign letter=W
bcdboot W:\Windows /s S: /f UEFI /v
# 核对
bcdedit /store S:\EFI\Microsoft\Boot\BCD /enum
```

完整证据与 OOBE 全流程 OCR 记录见
[gpu/FINDING-2026-12-16-woa11-qcow2-boot-ok.md](gpu/FINDING-2026-12-16-woa11-qcow2-boot-ok.md)。

> 另一个容易误判的：启动后**长期黑屏 + CPU 满载 + 读盘很慢**，不是卡死。
> 看 `SYSTEM\ControlSet001\Control\Session Manager` 的 `BootExecute`，
> 若是 `"autocheck autochk *"`，就是 `autochk` 在扫脏卷 —— **耐心等 ≥30 分钟**，
> 别 kill。反复 `kill -9` QEMU 会不断重新置脏标志，越 kill 越慢。

### 第 3 步：推到手机并启动

```bash
# 先把手机端脚本推上去（都在 scripts/phone/）
adb push scripts/phone/boot-win.sh scripts/phone/stop-vm.sh scripts/phone/restore-disk.sh /data/local/tmp/
adb shell su -c 'chmod 755 /data/local/tmp/*.sh'

# 把磁盘放到位（restore-disk.sh 会检查格式、空间，并校验 sha256）
adb push win.vhdx /data/local/tmp/win.vhdx
adb shell su -c 'sh /data/local/tmp/restore-disk.sh /data/local/tmp/win.vhdx'

# 启动（脚本会自己等 5900 空闲、启动后核对端口）
adb shell su -c 'sh /data/local/tmp/boot-win.sh'
adb forward tcp:5900 tcp:5900                    # VNC 固定 5900
# VNC 客户端连 127.0.0.1:5900（无密码）
```

> 磁盘丢了或换新盘时，直接跑 `restore-disk.sh <镜像>` 即可 ——它会自动识别
> VHDX / QCOW2 / VHD、检查 `/data` 剩余空间、必要时确认覆盖，最后算 sha256 校验。

> 💡 **想要 KVM 和录屏 / 串流 / QQ 图片同时可用？**
> 再刷一个 vendor_boot 软编回退补丁（改 dtb 2 字节，框架回退软编）：
> ```powershell
> .\scripts\flash-vendor-boot.ps1
> ```
> 详见 [docs/07-vendor-boot-swcodec.md](docs/07-vendor-boot-swcodec.md)

首次开机会跑 OOBE，5~15 分钟。到「连接网络」那页选 **【我没有 Internet 连接】** →
**【继续执行受限设置】** 建本地账户最省事。

---

## GPU 加速（KVM 路线）

> 完整记录：[`docs/10-kvm-arm64-venus.md`](docs/10-kvm-arm64-venus.md) ·
> [`gpu/STATUS.md`](gpu/STATUS.md) ·
> [`gpu/FINDING-venus-mali-import-fix.md`](gpu/FINDING-venus-mali-import-fix.md)
>
> 本节只讲 **KVM 路线**。TCG 路线另开仓库。

### 现在能用的

| 能力 | 状态 | 证据 |
|---|---|---|
| guest 内 OpenGL 硬件加速 | ✅ 可用 | `GL_RENDERER = virgl (Mali-G610 MC6)`，glmark2 **412 分**，比软渲染快 25–100× |
| guest 内 Vulkan（venus）设备枚举 | ✅ 可用 | `Virtio-GPU Venus (Mali-G610 MC6)` / api 1.4.307 / `DRIVER_ID_MESA_VENUS` |
| Vulkan 设备内存分配 | ✅ 已通 | `vkAllocateMemory` 三种内存类型全部 `VK_SUCCESS` |
| venus 协议链路 | ✅ 已通 | `CREATE_BLOB` ×3、`MAP_BLOB` ×3、`SUBMIT_3D` ×6，宿主侧大小完全匹配 |
| Vulkan 内存映射 | ⚠️ 只有第一页有 backing | 边界精确在 4096 字节，写 4096 及以后 guest 崩 |
| **卡点根因** | ✅ **已定位** | 宿主内核 `CONFIG_UDMABUF` 未开 |
| DXVK | ⏳ 未开始 | 等内核换好、venus 出帧 |

### 关键认知：Mali 不能「导出」，但能「导入」

本机厂商 Mali 驱动的 `VkExternalMemoryProperties` 报 dma_buf **features = 0x4（仅可导入）**，
opaque fd 什么都不报 —— 它**不能导出任何内存**。

所以宿主渲染器不能指望驱动给 fd，必须**自己从 `/dev/dma_heap/*` 分配 dma-buf，再导入给驱动**：

```
open("/dev/dma_heap/system-uncached") → DMA_HEAP_IOCTL_ALLOC → fd
   → vkAllocateMemory(VkImportMemoryFdInfoKHR{DMA_BUF, fd}) → 成功
```

设备实测（`gpu/releases/dmabuf_import_test.c`，**不需要 root**）：

```
device: Mali-G610 MC6  api=1.4.363
features: geometryShader=1 fillModeNonSolid=1 multiViewport=1
          shaderClipDistance=1 shaderCullDistance=1
          robustBufferAccess=1 dualSrcBlend=1 textureCompressionBC=1
heap system / system-uncached / mtk_mm / mtk_mm-uncached → 四个全部 import + map 成功
```

heap 选择（写进补丁的逻辑）：

| 内存类型 | heap | 原因 |
|---|---|---|
| `HOST_CACHED` 且非 `HOST_COHERENT` | `system` | WSI 软件路径要 CPU 回读帧，缓存堆快约一个数量级 |
| `HOST_COHERENT` | `system-uncached` | guest 映射后不做 `DMA_BUF_IOCTL_SYNC`，缓存堆会出缓存行级撕裂 |
| 回退 | `mtk_mm-uncached` → `mtk_mm` | 联发科机型专属 heap |

### 自己构建宿主渲染器（不需要 WSL）

```bash
bash gpu/scripts/build-virgl-venus-android-win.sh
```

需要 Windows 侧的 Android NDK r27.x + meson + ninja + git + python3。
产物三个文件，推到手机 `/data/local/tmp/venus2/` 即可，**不用重编 QEMU** ——
QEMU 的 virglrenderer 是外挂进程，换 `libvirglrenderer.so` 和 `virgl_render_server` 就够了。

源码改动与踩坑说明：[`gpu/virgl-venus-android/README.md`](gpu/virgl-venus-android/README.md)

### 启动

```bash
# 宿主侧（root 只用于启动渲染器；Vulkan 与 dma_buf 本身不需要 root）
adb shell su -c 'sh /data/local/tmp/boot-venus-fix.sh 256M'

# guest 侧 —— 注意 /dev/dri/renderD128 是 root:render，普通用户要 sudo
sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
         VN_PERF=no_fence_feedback \
         vulkaninfo --summary
```

两个必须的环境变量：

- `RENDER_SERVER_EXEC_PATH=/data/local/tmp/venus2/virgl_render_server`
  —— venus proxy 默认 fork `/libexec/virgl_render_server`，Android 上没有这个路径，会静默失败
- `VN_PERF=no_fence_feedback` —— 不加会卡在 ring seqno 等待

### 当前的唯一卡点：内核缺 `CONFIG_UDMABUF`

诊断已经收敛到单一原因，证据链完整：

| 环节 | 实测结果 |
|---|---|
| guest 创建 blob | ✅ `0x10c` ×3 |
| guest 映射 blob | ✅ `0x208` ×3 |
| guest 提交 3D | ✅ `0x207` ×6 |
| 宿主分配 dma-buf | ✅ `blob_size 1048576 / real_fd_size 1048576` |
| 宿主导出给 QEMU | ✅ `fd_type 0`（DMABUF），大小完全匹配 |
| **dma-buf → KVM guest RAM** | ❌ 只有第一页有 backing |

逐点单字节写的实测边界：

```
offset 0    -> OK
offset 1    -> OK
offset 4095 -> OK
offset 4096 -> guest 崩（kvm run failed Bad address）
```

原因：QEMU 用 `memory_region_init_ram_ptr()` 把 blob 当 **guest RAM**，
要求这段内存能进 KVM 二级页表。普通 dma-buf 做不到，**必须经 udmabuf 转**。

内核源码 `drivers/dma-buf/Kconfig` 里这个选项的帮助文本原话：

> *"A driver to let userspace turn memfd regions into dma-bufs.
> Qemu can use this to create host dmabufs for guest framebuffers."*

—— 就是为这个场景写的。

本机实测：

```
# CONFIG_UDMABUF is not set
$ ls /dev/udmabuf
No such file or directory
```

依赖全部满足，只差打开开关：

```
CONFIG_DMA_SHARED_BUFFER=y
CONFIG_MEMFD_CREATE=y
CONFIG_EXPERT=y
```

**解法**（2026-12-11 修正，比原先的方案省事得多）：

原以为要重编整个内核并刷 boot.img。实际核查后发现 **virtio-gpu 是 `.ko` 模块，
不在内核本体里** —— 所以可能只需要加一个模块。

### 核查结论

| 检查项 | 结果 | 依据 |
|---|---|---|
| virtio-gpu 是否模块 | ✅ 是 | `Image` 里 `virtio_pci`/`virtio_gpu` 字符串均为 0 次 |
| `CONFIG_MODVERSIONS` | ✅ 开启 | `Image` 里有 `__kcrctab_gpl` + `disagrees about version of symbol` |
| udmabuf 所需导出符号 | ✅ **全部齐备** | 12/14 命中，缺的 2 个是内联函数/类型名 |
| GPL 许可要求 | ✅ 满足 | 源码本身就是 `MODULE_LICENSE("GPL v2")` |

### 剩下两个待解决项

1. **符号 CRC**（因为 MODVERSIONS 开着）
   `Module.symvers` 本质是「符号名 → CRC」映射表，而每个现成 `.ko` 自己也带
   `__versions` 段。udmabuf 用的符号大多是通用符号，别的模块很可能也引用，
   **可以从设备上的 `.ko` 反查 CRC**。

2. **内核头文件**
   最好从 Pandora 源码提取；否则用 XagaForge 的 5.10 树试
   （udmabuf 只用极稳定的接口，同基座下大概率兼容）。

### 完整文档

- [`gpu/FINDING-venus-needs-udmabuf.md`](gpu/FINDING-venus-needs-udmabuf.md) —— 根因与机制
- [`gpu/FINDING-virtio-is-module.md`](gpu/FINDING-virtio-is-module.md) —— virtio 模块化的发现
- [`gpu/FINDING-udmabuf-symbols-ok.md`](gpu/FINDING-udmabuf-symbols-ok.md) —— 符号可行性验证
- [`gpu/FINDING-pandora-kernel-package.md`](gpu/FINDING-pandora-kernel-package.md) —— 内核包分析
- [`gpu/CHECKLIST-pandora-flash.md`](gpu/CHECKLIST-pandora-flash.md) —— 刷入前提核查
- [`gpu/PLAN-enable-udmabuf.md`](gpu/PLAN-enable-udmabuf.md) —— 实施方案

### 其他已知限制

- **`vkmark` 还没出过分**：等内核换好。
- **vtest 走网络已被证伪**：vtest 用 `SCM_RIGHTS` 传 fd，TCP 中继带不了文件描述符
  （`MESA-VIRTIO: invalid cmsghdr`）。跨 VM 边界只能走 virtio-gpu blob。
- **命令编号曾记录错误**：早期文档里的 venus 命令编号是凭印象写的，全错。
  权威表见 FINDING 文档，从 QEMU 源码的 `enum virtio_gpu_ctrl_type` 算出。

### Windows guest + DXVK 的下一步

Windows ARM64 guest 要拿到 Vulkan，需要 virtio-gpu 的 **WDDM 2.0 渲染驱动**：

| 组件 | 来源 |
|---|---|
| `viogpu3d`（WDDM 2.0 KMD + Venus ICD） | [`arehnman/yttrium-virtio-gpu`](https://github.com/arehnman/yttrium-virtio-gpu/releases) 的 ARM64 发布包 |
| 备选预编译包 | [`milesbuckton/kvm-guest-drivers-windows`](https://github.com/milesbuckton/kvm-guest-drivers-windows) |
| 上游 PR | [virtio-win#1753](https://github.com/virtio-win/kvm-guest-drivers-windows/pull/1753)（作者实测 Windows 11 ARM64 guest 桌面/DWM 跑在 Venus 上） |

顺序：先修好宿主侧映射 → 再装 `viogpu3d` 让 Windows 拿到 Venus 设备 → 最后才谈 DXVK。

---

## 目录导航

| 文件 | 内容 |
|---|---|
| [README.en.md](README.en.md) | **English version of this README**（一句话原理 + 完整三步骤）|
| [docs/01-enable-kvm.md](docs/01-enable-kvm.md) | **开启 KVM 完整流程**：原理、校验链分析、刷入与验证 （[English](docs/en/01-enable-kvm.md)）|
| [docs/02-build-and-sign.md](docs/02-build-and-sign.md) | **构建与签名步骤详解**：NoGZ 补丁怎么改、pwnage 怎么签、超分区怎么处理 （[English](docs/en/02-build-and-sign.md)）|
| [docs/03-windows-vm.md](docs/03-windows-vm.md) | Windows 11 ARM64 磁盘：释放镜像、写引导、绕过 TPM、注入驱动 （[English](docs/en/03-windows-vm.md)）|
| [docs/04-usage.md](docs/04-usage.md) | **使用方法**：QEMU 参数逐条说明、VNC、网络、性能调优 （[English](docs/en/04-usage.md)）|
| [docs/05-gotchas.md](docs/05-gotchas.md) | **坑清单**（13 条，全是我们踩过的）| （[English](docs/en/05-gotchas.md)）|
| [docs/06-mainline.md](docs/06-mainline.md) | 进阶：换主线 Linux + KDE 的路线 （[English](docs/en/06-mainline.md)）|
| [docs/appendix-atf-reverse.md](docs/appendix-atf-reverse.md) | **附录：preloader 逆向结论**（SBC 来自 eFuse、两段式 `[SBC]` 校验链、ATF 装载点）（[English](docs/en/appendix-atf-reverse.md)）|
| [tee/](tee/) | **成品 tee 镜像**（已签名，可直接刷）+ 适配基座对照表 |
| [profiles/](profiles/) | 固件 profile（ATF/LK 偏移定义）|
| [tools/](tools/) | 为新固件重新定位 profile 的逆向工具 |
| [scripts/](scripts/) | 一键脚本（构建 VHDX / 提驱动 / 开 KVM）|
| [docs/07-vendor-boot-swcodec.md](docs/07-vendor-boot-swcodec.md) | **vendor_boot 软编回退补丁（已验证）**：让 KVM 和录屏 / 串流 / 图片共存 |
| [scripts/write-boot-manual.ps1](scripts/write-boot-manual.ps1) | **绕开 `bcdboot` 手工写 UEFI 引导**（宿主开了 Secure Boot 时，`bcdboot` 会因缺 `EFI_EX` 而失败 —— 见 [docs/05](docs/05-gotchas.md) 第 12 条）|
| [scripts/flash-vendor-boot.ps1](scripts/flash-vendor-boot.ps1) | **一键刷 vendor_boot 软编回退补丁**：KVM 与录屏/串流共存（自动备份+基座匹配+回读校验）|
| [scripts/phone/](scripts/phone/) | **手机端脚本**：`boot-win.sh` 启动 / `stop-vm.sh` 停止 / `restore-disk.sh` 恢复磁盘 / `qemu-wrapper.sh` 让 DroidVM 应用自己也能跑 |
| [gpu/](gpu/) | **GPU 加速子系统**：两条独立路线的总览、ICD、补丁清单、探测脚本（[README](gpu/README.md)）|
| [gpu/STATUS.md](gpu/STATUS.md) | **GPU 加速进度（诚实版）**：严格区分「已实测」与「待验证」，含与已有工作的边界说明 |
| [docs/09-tcg-x64-vmvga.md](docs/09-tcg-x64-vmvga.md) | **路线 A：x86 + vmvga**（宿主侧 DXVK，配 TCG）。含 G1 闸门实测记录 |
| [docs/10-kvm-arm64-venus.md](docs/10-kvm-arm64-venus.md) | **路线 B：ARM64 + Venus/PanVK**（B1 2D / B2 Linux vkcube / B3 Windows 3D）|

---

## 常见问题

**Q: 为什么 VNC 连不上？**

两种情况要分开看，别混：

**① 用本项目 `boot-win.sh` 启动（命令行路线）**
> QEMU 的 `-vnc host:N` 里 `N` 是 **display 号**，端口 = `5900 + N`。
> 写成 `-vnc :5900` 实际监听的是 **11800**（不是 5900！）。
> 而且端口被占时 QEMU **不报错，而是静默挪到下一个 display**（→ 5901），
> 所以 `scripts/phone/boot-win.sh` 会先等端口空闲、启动后再核对实际端口。

**② 用 DroidVM 应用自己的配置启动**
> 这里还有三个坑：
> - `vms.json` 里 `screens.*.vnc.port` 的默认值是 **`-1`**，意思是「自动挑一个」
>   —— **每次启动端口都可能不一样** ✗，你 `adb forward tcp:5900` 转发的端口没人听
> - 应用**手动创建**的 VM 用 `-pflash` 加载固件，要求固件文件正好 **64 MiB**，
>   而自带固件只有 768 KiB → 直接报
>   `cfi.pflash01 ... requires 67108864 bytes ... provides 786432 bytes` ✗
>   （修复思路：把固件补零到 64 MiB，见 [docs/05](docs/05-gotchas.md) 第 8(d) 条）
> - 应用自己建的配置**本身就跑不起来**（缺 `-netdev` 和 balloon，需要包装脚本补）；
>   而**手改 `vms.json` 又会让应用读不出来** ✗
>
> **所以本项目直接走命令行路线**，绕开这些：端口固定 5900、参数完全可控。
> 细节见 [scripts/phone/README.md](scripts/phone/README.md)。

> **📌 2026-12-07 更新：GPU 加速正在做，进度见 [gpu/STATUS.md](gpu/STATUS.md)**
>
> 已完成：PanVK 41/41 · venus 渲染链路 · Mali 兼容层 6 特性 · apiVersion 1.4 · QEMU 11.1.2 编到 Android（带 `venus=on`）
> 待验证：KVM + venus 联合（需要一台有 KVM 的设备在线）

**Q: Windows 有没有 GPU 加速？**
> **分三档看，不要混成一件事** ✗：
>
> **① 2D 显示加速 —— 已支持** ✓
> `-device virtio-gpu-pci` + virtio-win 的 `viogpudo`（WDDM display-only）。能改分辨率、桌面不花屏。
> 但 `viogpudo` **没有 3D 能力**，Win11 的 DWM 会自动退到 **WARP**（微软软件光栅化）——
> 桌面合成 / Office / 浏览器 / 视频完全够用，卡的是游戏和重度 3D。
>
> **② ARM64 的 3D 硬件加速 —— 分阶段推进中** ⚠️
> 走 `virtio-gpu` + **Venus** + 宿主 **PanVK** 的路线，**不是** virgl（那是 Linux 客机的路径）。
> 关键前提已实测通过：PanVK 在本机（Mali-G610 v10）上 **41/41 全通过**
> （`kbase: CSF driver, uAPI version 1.18`、`queue_group_create layout=32`）。
> 剩下的拼图是 `viogpu3d`（WDDM-on-Venus，上游仍是 draft）。
> 详见 [docs/10-kvm-arm64-venus.md](docs/10-kvm-arm64-venus.md) 与 [gpu/](gpu/)。
>
> **③ x86 Windows 的 3D 加速 —— 另一条独立路线** ⚠️
> 用 **vmvga**（QEMU 宿主侧跑 DXVK）+ **TCG**，只适用于 Win7 / Vista / XP 这类 x86 客机。
> 它和 KVM + ARM64 完全不通用（VMware 没有 ARM64 版 SVGA3D 驱动）。
> 详见 [docs/09-tcg-x64-vmvga.md](docs/09-tcg-x64-vmvga.md)。
>
> **Linux 客机的 GPU 加速**仍是 [主线 Linux 路线](docs/06-mainline.md) 的领域，那是第三件事。

**Q: 卡顿怎么办？**
> 主要看**显示路径**。加 `-vnc ...,lossy=on` 能把每帧数据量从 3.0 MB 降到 **0.36 MB（1/8.3）**。
> 另外实测 adb 转发隧道有 **276 MB/s**，所以网络本身不是瓶颈 —— 别在网络上瞎折腾。
> 详见 [docs/04](docs/04-usage.md)。

**Q: 能不能不 Root？**
> 不能。没有 Root 就改不了 `tee_a`，也就没有 KVM。见上面的警告。

**Q: 能不能用别的 Windows 版本？**
> 需要 **ARM64** 的 Windows。x64 的在 ARM 上只能软件模拟（极慢），没有意义。

**Q: 刷了 `tee` 会不会影响日用（银行 App / Play Integrity / DRM / 视频解码）？**

**要分成两件事看，不要混** ✗：

**① 应用检测（银行 App / Play Integrity / DRM 认证）—— 不影响** ✓
> 补丁只改变 **EL2 的归属**，不碰 **TEE**。
> 实测（未刷 / 已刷 A/B 对照，逐项一致）：KeyMint 硬件密钥证明、Gatekeeper、
> Widevine/DRM 认证、指纹与人脸、Secure Element **全部正常**。
>
> 另外：**`verifiedbootstate = orange`（BL 解锁）本来就是 Play Integrity 的杀手**，
> 跟你刷不刷 `tee` 无关。

**② 但裸组合会有实际代价 —— 硬件视频解码失效（有已验证的解）** ✗→✓
> 裸组合（NoGZ tee + 原厂 vendor_boot）实测（刷前/刷后/刷回 三次对比）：
>
> | | 刷之前 | 刷之后 | 刷回后 |
> |---|---|---|---|
> | Moonlight | ✅ | ❌ 无响应 | ✅ |
> | UU 远程 | ✅ | ❌ 用不了 | ✅ |
> | QQ 图片 | ✅ | ❌ 不显示 | ✅ |
> | 内部存储 | ✅ | ⚠️ 可能开机不挂载 | ✅ |
>
> **原因**：MTK 的硬件编解码依赖 `mtk_sec_heap` + `gz_tz_system` + `cmdq_sec_drv`，
> GZ 拿不到 EL2 后这条链就断了 ✗（与基座匹不匹配无关，同基座补丁一样出现）
>
> ✅ **解（2026-10-08 已完整验证）**：再刷 [vendor_boot 软编回退补丁](docs/07-vendor-boot-swcodec.md)
> → 硬编解绑、框架回退软编 → **KVM 与录屏/串流/图片同时可用**（软编性能代价：1080p 无碍，4K 可能卡）

**→ 结论** ✓
> 功能上可以日用（装 swcodec 补丁后），软编有性能/功耗损耗，重度视频场景不佳。
> 想要完整 GPU 加速的虚拟机 → 走 [主线 Linux](docs/06-mainline.md) 路线。
> 完整实测见 [tee/README.md](tee/README.md)。

---

## 致谢与溯源

NoGZ 补丁工具的演进链（本仓库是最新一代）：

- [`woaphone/mtk-mod-tee-nogz`](https://github.com/woaphone/mtk-mod-tee-nogz) —— **真原项目**：
  搞清 ATF→EL2 交接机理并做出 NoGZ 补丁工具（yunluo / peral 两个 profile，附带 Codex skill）
- [`MT6895-Mainline/mtk-mod-tee-nogz`](https://github.com/MT6895-Mainline/mtk-mod-tee-nogz) ——
  其 fork：新增 xaga profile（`bd4b13a7…` 基座批次）与 ATF-only 发行（[v1.0 release](https://github.com/MT6895-Mainline/mtk-mod-tee-nogz/releases/tag/v1.0)）
- **本仓库** —— 在上游基础上新增 xagapro（`f8f286f1…`）/ shuilanA15（`a91f5ded…`）
  两个基座的 profile 逆向、实机验证与全流程自动化
  （一键构建/刷入/回退、lk 配对处理、完整疑难解答与实测数据）
- [`kasnria001/pwnage24mtk`](https://github.com/kasnria001/pwnage24mtk) —— MTK 证书签名绕过工具
- [`MT6895-Mainline`](https://github.com/MT6895-Mainline) —— 这台机器的主线移植项目
- [kde-yyds](https://space.bilibili.com/2008726064)（GitHub: [kde-yyds](https://github.com/kde-yyds)）—— 同机主线 Linux 进展记录，本项目的灵感来源

## License

本项目**代码、脚本与文档**采用 [MIT 许可证](LICENSE)。

> ⚠️ [`tee/`](tee/) 下的厂商固件镜像（含 MediaTek 与设备厂商的二进制、证书链）
> **不在 MIT 许可范围内**，仅供在你自有硬件上做互操作性研究使用。
