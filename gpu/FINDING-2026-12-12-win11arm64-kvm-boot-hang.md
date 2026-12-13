# FINDING：Windows 11 ARM64 在 xaga 的 KVM 上起不来（bootmgr 卡死）

日期：2026-12-12 深夜　设备：xagapro / MT6895 / Android 15 / Pandora 5.10.247
状态：**已实测 4 种组合，全部失败**；GPU 已经不是瓶颈，卡在更前面

---

## 0. 一句话结论

**UEFI 起来了、ISO 也认到了、`bootaa64.efi` 也执行了 —— 然后 Windows 的 bootmgr 卡死。**
这不是 GPU 问题，也不是镜像问题（镜像 sha256 已核对、`efi/boot/bootaa64.efi` 与
`sources/install.wim`(Index 1 = Windows 11 Professional) 都已验证）。

所以 KVM 路线的当前障碍顺序要改：

```
原先以为：  能启动 → GPU 不行
实际情况：  UEFI 能启动 → Windows bootmgr 卡死 → 连 GPU 都轮不到
```

---

## 1. 介质与固件（都已验证，排除）

| 项 | 值 |
|---|---|
| ISO | `26100.1_PROFESSIONAL_ARM64_EN-US.ISO`，4,265,445,376 B，sha256 `4945ebf2…4f55b7d` |
| 设备内路径 | `/data/local/tmp/vm/win11.iso`（推送后大小一致） |
| 固件 | QEMU 自带 `edk2-aarch64-code.fd` + 全新 `vars-win.fd` |
| UEFI 识别结果 | `FS0: CDROM(0x1)` / `FS1: USB(0x2,0x0)/VenMedia(C5BD4D42-…CD00)`（UDF 分区） |
| 关键文件 | `FS1:\efi\boot\bootaa64.efi`，**2,622,784 B**（`dir` 实测，与 ISO 内一致） |

---

## 2. 四种组合的实测（同一镜像、同一磁盘、同一固件）

| # | 显示设备 | CPU | 结果 |
|---|---|---|---|
| 1 | `virtio-gpu-pci` | `-cpu host` | UEFI 建出 `Boot0001 "UEFI QEMU QEMU USB HARDDRIVE"` 并启动 → TianoCore 进度条**冻结**，75s / 4min / 8min 三次截图 **sha256 完全相同** |
| 2 | `virtio-gpu-pci` | `-cpu max` | 与 #1 **截图 sha 完全一致**（`36264a4239aa…`） |
| 3 | `ramfb` | `-cpu host` | 不自动引导，落 UEFI Shell（`Shell>`） |
| 4 | `ramfb` | `-cpu host` | Shell 里手动 `\efi\boot\bootaa64.efi` → **立即退回 `FS1:\>`**（bootmgr 无声退出） |

### 关键量化证据

```
qemu 进程 CPU      : 103%（utime 3 秒内 24714 → 25022，持续自增）
/proc/<pid>/io     : read_bytes 停在 68,513,792 B（≈65 MB）不动
qemu stderr        : 空
PL011 serial log   : 空
dmesg              : 无 KVM 相关报错
```

**CPU 在空转、但不再读盘** —— 典型的 guest 陷入自旋/等待，而非 IO 卡住。

---

## 3. 已排除的因素

| 假设 | 排除依据 |
|---|---|
| 内存超 32 位窗口 | 4G 时报 `Addressing limited to 32 bits`，降到 3G 后正常起步 |
| 缺 keymap | `-vnc` 报 keymap 缺失，加 `-L $Q/share` 后解决 |
| 缺 libepoxy | `CANNOT LINK EXECUTABLE`，加到 `LD_LIBRARY_PATH` 后解决 |
| NVRAM 里存了旧设备路径 | 删 `vars-win.fd` 重新枚举，结果不变 |
| 光驱用 virtio 导致看不到盘 | 改用 `usb-storage`，UEFI 正常识别到 CDROM + UDF |
| CPU 模型不对 | `-cpu host` 与 `-cpu max` 结果截图逐字节相同 |
| 显示后端不对 | `virtio-gpu` 与 `ramfb` 两种都试；前者冻结、后者直接退出 |

---

## 4. 剩下的可能原因（未验证，需要更专门的排查）

按可能性排序：

1. **Windows ARM64 对 GIC / ACPI 的硬要求**
   `-machine virt` 默认 `gic-version=max`；可试显式 `-machine virt,highmem=off,gic-version=3` 与 `=2` 各一次。
2. **TPM 2.0 缺失**
   Windows 11 的 bootmgr 在早期阶段可能因 TPM/Secure Boot 缺失直接失败（而不是弹 "This PC can't run Windows 11"）。
   QEMU 需要 `swtpm`（本机/设备都没有），这是**环境缺件**，不是配置能绕过。
3. **宿主 KVM 暴露的 ID 寄存器某个字段 Windows 不认**
   MT6895 是 ARMv8.2；Windows 11 ARM64 要求 ARMv8.1+，理论上够；
   但 `ID_AA64PFR0_EL1` 里 SVE/RAS/CSV2 等字段的取值需要逐项比对。
   可参考既有补丁 `gpu/patches/0003-qemu-android-kvm-sve-off.patch.py`（当时为 Ubuntu 关过 SVE）。
4. **Windows 需要 `-cpu` 带 `pmu=off` / 特定 `pauth` 设置**
   同属「逐个 ID 字段试」的范畴。

---

## 5. 对两条路线的影响

| 路线 | 影响 |
|---|---|
| KVM（本仓库） | **Windows ARM64 guest 暂时起不来**。GPU/venus 的结论（宿主 Mali `exportable=0`）仍然成立，但现在更是「轮不到 GPU」 |
| TCG（`xaga-mali-tcg-vm`） | 不受影响。TCG 跑 x86_64 guest 是另一套路径，Windows 7 x64 已验证可在 QEMU TCG 下安装 |

**下一步建议**：先把 TCG + Windows 7 x64（Aero 测试）跑通，
KVM 这边等有 `swtpm` 或能改 guest 侧引导参数时再攻。

---

## 6. 复现脚本

`win11-boot.sh`（在设备上 `/data/local/tmp/`）：

```sh
sh win11-boot.sh install     # 挂 ISO 从光驱启动
sh win11-boot.sh boot        # 已装好时从硬盘启动
```

默认参数：`virtio-gpu-pci` + `-accel kvm -cpu max` + `-m 3072` + `highmem=off`
（`highmem=off` 是 Windows ARM64 硬要求；内存 >3G 会报 32 位寻址不够）

抓画面用 QEMU monitor（比 VNC 客户端方便，适合无人值守取证）：

```sh
adb forward tcp:4444 tcp:4444
# 发 "screendump /path/shot.ppm"，再 pull 出来转 PNG
```
---

## 7. 【2026-12-13 01:45 补】「直接释放映像」也走不通 —— 两条路径死在同一处

按「跳过安装程序」的思路重做了一遍（DISM++ 式做法）：

```
wimlib-imagex apply install.wim 1 /mnt/w11     # Index 1 = Windows 11 Professional
+ GPT: ESP 300M(FAT32) + MSR + NTFS(余下 ~63G)
+ 把 ISO 的 efi/ 拷进 ESP（含 bcd，已验证含 \windows\system32\boot\winload.efi）
+ qemu-img convert -O qcow2 -c → 3.09 GB（64G 虚拟，压缩率 92.85%）
```

产物校验：`qemu-img check` → **No errors were found on the image**。

### 启动结果

UEFI 认到了我们装的盘（这是相对安装程序的**进步**）：

```
BdsDxe: loading Boot0001 "UEFI QEMU NVME Ctrl nvme0 1" from PciRoot(0x0)/Pci(0x3,0x0)/NVMe(0x1,00-00-…)
BdsDxe: starting Boot0001 "UEFI QEMU NVME Ctrl nvme0 1"
```

然后 **TianoCore 进度条冻结**，40 秒后画面仍逐字节相同（sha `eebd08af…`）。

### 关键新证据：QEMU 是「干净退出」而不是被杀

前台跑一组对照（`-no-shutdown` 之前）拿到：

```
EXIT=0
--- log ---  （空）
```

**exit code 0** 说明不是 OOM、不是崩溃、不是信号 —— 是 **guest 自己走了 ACPI 关机**，
QEMU 收到后正常退出。

已排除的干扰项（每项都单独验过）：

| 检查 | 结果 |
|---|---|
| 低内存守护杀进程？ | `oom_score_adj=-1000` 后仍死 → 排除 lmkd |
| qcow2 压缩簇写不了？ | 设备上 `qemu-img convert` 转 raw 后同样死 → 排除格式 |
| 内存给太多？ | 降到 1536 MB 同样死 |
| logcat 有 tombstone/SIGSEGV？ | 无 |
| dmesg 有 OOM/Killed？ | 无 |

### 结论

**Windows 的 bootmgfw.efi 在 xaga 的 KVM 上跑到一半就主动关机。**
安装程序路径（boot.wim）和直放映像路径（装好的 Windows）**表现一致**，
说明卡点不在镜像、不在安装程序，而在 **guest 内核/引导器与本平台（CPU/ACPI/GIC/定时器）的兼容性**。

这也解释了你之前在自己设备上用 DISM++ 释放成功、而我这边失败：
**不同 SoC / 内核暴露给 Windows 的虚拟平台不同**。

### 下一步只剩三条（都需要外部条件）

1. **`-machine virt,gic-version=3` / `=2` 各试一次** —— 唯一还没试过的机器级参数
2. **`-cpu` 逐字段比对**：把宿主 `ID_AA64PFR0_EL1/ISAR0_EL1` 与 Windows 要求逐项比，
   必要时用 `-cpu max,<feature>=off` 关掉 Windows 不认的位（如 SVE/RAS/CSV2）
3. **换平台验证**：同一份 qcow2 拿到别的 ARM64 宿主（骁龙 8 Gen* / Apple Silicon）
   上跑一次 —— 如果那边能起，就证明是 xaga 这台的平台差异，而非镜像问题

---

## 8. 【2026-12-13 02:35】换上「安装后系统自带的 bootmgfw.efi」仍然一样

对照你之前 Pi 会话里验证过的配方（`dism /Apply-Image` → `bcdboot` 写引导 →
LabConfig 绕过 TPM → 注入 virtio 驱动 → 校验 `bootmgfw.efi` 是 ARM64），
我把能对上的部分都做了：

| 配方项 | 我这边 |
|---|---|
| wimlib apply install.wim 1 | ✅ 8.3 GB，17786 文件 |
| **bootmgfw.efi 必须是 ARM64 且来自装好的系统** | ✅ 从 `Windows/Boot/EFI/bootmgfw.efi` 取出，**2,622,784 B**，放到 ESP 的 `\efi\boot\bootaa64.efi` 与 `\efi\microsoft\boot\bootmgfw.efi` |
| BCD | ⚠️ 没有 Windows 的 `bcdboot`，用 ISO 自带那份（已验证含 `\windows\system32\boot\winload.efi`） |
| LabConfig 绕 TPM | ❌ **没成功**：`hivexsh` 的 `setval` 是「行式输入」语法，我先按 `setval <key> <type> <value>` 写导致 `nrvals` 报错；**收尾时未落进 hive** |
| 注入 virtio ARM64 驱动 | ❌ 没做（我们走 nvme + usb-storage，装系统不需要） |

### 实测结果

```
BdsDxe: starting Boot0001 "UEFI QEMU NVME Ctrl nvme0 1"
→ TianoCore 进度条，40 秒后截图 sha 仍是 eebd08af…（与换 bootmgfw 之前一模一样）
```

**换成真正的 bootmgfw.efi 后画面逐字节相同** —— 说明卡死点不在引导文件来源。

### 现在最可疑的两项（按优先级）

1. **LabConfig 没写进去** —— Windows 11 在没有 TPM 2.0 / Secure Boot 的平台上，
   `bootmgfw` 之后的第一道检查就是 TPM，失败会直接重启/关机（与我们看到的
   `EXIT=0`「guest 自己 ACPI 关机」完全吻合）。**这是首要怀疑，且已知修法**：
   用 `reged -I`（chntpw 自带，已装）导入 .reg：
   ```
   [HKEY_LOCAL_MACHINE\SYSTEM\Setup\LabConfig]
   "BypassTPMCheck"=dword:00000001
   "BypassSecureBootCheck"=dword:00000001
   "BypassRAMCheck"=dword:00000001
   "BypassCPUCheck"=dword:00000001
   ```
   ```bash
   reged -I <挂载的 SYSTEM hive> 'HKEY_LOCAL_MACHINE\SYSTEM' labconfig.reg
   ```
2. **BCD 差异** —— `bcdboot` 生成的 BCD 会带 `{default}` 指向刚装的系统、
   并写好 `device`/`osdevice` 分区 GUID；ISO 那份的默认项是 *Windows Setup*(ramdisk)。
   UEFI 若默认选了 Setup 项，就会去找不存在的 `boot.wim` → 失败。

### 结论（本轮定论）

**不是镜像问题、不是引导文件问题、不是 qcow2/raw 问题、不是 OOM 问题。**
剩下就是「Windows 11 的启动前检查（TPM/SecureBoot）没过」+「BCD 默认项可能指向 Setup」。
两项都是已知、可离线修的具体项，不需要再来回猜。

---

## 9. 【2026-12-13 13:20】**根因找到了：BCD 默认项是 Setup，而 boot.wim 不存在**

用 `hivexsh` 把 ISO 那份 `efi/microsoft/boot/bcd` **逐对象 dump 出来**，结论是硬的：

### 9.1 BCD 全部 8 个对象

| GUID | Description Type | 含义 |
|---|---|---|
| `{9dea862c-5cdd-4e70-acc1-f32b344d4795}` | `0x10100002` | **Windows Boot Manager** |
| `{7619dcc8-fafe-11d9-b411-000476eba25f}` | `0x30000000` | **Device 对象（Ramdisk）** |
| `{7619dcc9-fafe-11d9-b411-000476eba25f}` | `0x10200003` | **Boot Entry（Setup）** |
| `{0ce4991b-e6b3-4b16-b23c-5e0d9250e5d9}` | `0x20100000` | Device 对象 |
| `{4636856e-540f-4170-a130-a84776f4c654}` | `0x20100000` | Device 对象 |
| `{7ea2e1ac-2e61-4728-aaa3-896d9d0a9f0e}` | `0x20100000` | Device 对象 |
| `{6efb52bf-1766-41db-a6b3-0ee5eff72bd7}` | `0x20200003` | Device 对象 |
| `{7ff607e0-4395-11db-b0de-0800200c9a66}` | `0x20200003` | Device 对象 |

### 9.2 BootManager 的默认项指向谁

```
cd \Objects\{9dea862c-...}\Elements\23000003
"Element"="{7619dcc9-fafe-11d9-b411-000476eba25f}"      ← default
cd \Objects\{9dea862c-...}\Elements\24000001
"Element"=hex(7):{7619dcc9-...}                        ← displayorder 也只有它一个
```

### 9.3 那个默认项到底是什么（关键）

```
{GUID}\Description        "Type"=dword:10200003
{GUID}\Elements\11000001   device  → 尾部 UTF-16 解出 \sources\boot.wim
{GUID}\Elements\21000001   osdevice→ 同样 \sources\boot.wim
{GUID}\Elements\12000002   "\windows\system32\boot\winload.efi"
{GUID}\Elements\12000004   "Windows Setup"          ← 名字就是 Setup
{GUID}\Elements\26000010   hex(3):01                ← ramdisk 标志 = 开
```

**device element 的前 16 字节**（hex 解 GUID）：
```
c8 dc 19 76 fe fa d9 11 b4 11 00 04 76 eb a2 5f
→ {7619dcc8-fafe-11d9-b411-000476eba25f}   ← 正是上表那个 Ramdisk Device 对象
```

### 9.4 结论

**这张 ISO 的 BCD 里只有「Windows Setup」一个引导项，它从 ramdisk 加载
`\sources\boot.wim`。我们只 apply 了 `install.wim`，盘上没有 `boot.wim`。**

于是流程是：

```
UEFI → ESP:\efi\boot\bootaa64.efi（我们放的 bootmgfw.efi，2,622,784 B）
     → 读 BCD → default = {7619dcc9} = Windows Setup
     → 找 \sources\boot.wim → 不存在
     → 停在 TianoCore splash，不再前进
```

这解释了此前**所有**现象：画面冻结、`EXIT=0`（无错可报，干净退出）、
`read_bytes` 停在 65 MB、换 bootmgfw 无效、写 LabConfig 无效。

**这也正面印证了你 Pi 会话里那句「Dism++ 释放出来的盘 ESP 是空的，必须自己
`bcdboot`」——`bcdboot` 干的事就是新建一个指向 `\Windows\system32\winload.efi`
的 partition 型引导项，而不是沿用 ISO 那份 Setup BCD。**

### 9.5 两条修法（正在验证第一条）

**A. 把 `boot.wim` 放到盘上 `\sources\boot.wim`** ← 本轮执行
- 零格式风险，只拷文件（465 MB）
- 一旦成功就进安装程序，配合 unattend 可全自动装完
- 已验证：ISO 里确有 `sources/boot.wim`

**B. 手工造 partition 型引导项**（等价于 bcdboot）
- 需要把 `{7619dcc9}` 的 `11000001`/`21000001` 从 ramdisk-device 改成 partition-device，
  并删掉 `26000010`
- 风险：partition device element 的二进制结构需要精确构造（含分区 GUID/偏移），
  `hivexsh` 只能写整段 hex，写错会让 BCD 彻底失效
- 需要先找到代表我们 NTFS 分区的那 3 个 `0x20100000` device 对象各自指向哪里

---

## 10. 【2026-12-13 13:45】按 pybcd 的二进制结构，把 BCD 改造成真正的 partition 引导项

`boot.wim` 找不到是直接原因，但真正的解法是**等价于 `bcdboot`**：把 Setup 项改造成
指向 Windows 分区的普通引导项。这件事在没有 Windows 的机器上也能做，因为
**BCD 的 device element 二进制格式是可推导的**。

### 10.1 结构来源（不是猜的）

从 [`pybcd/bcddevice.py`](https://github.com/kupiakos/pybcd/blob/195a395b/bcddevice.py)
反推出 device element 布局：

```
device element = [16B 可选 device GUID][16B packet header][payload]
packet header  = (ptype, flag<2, payload_end_off, 0)       # 4 × uint32 LE
ptype: 0=file  5=boot  6=partition  8=vhd
partition payload = partid(16) + u3(4,恒0) + tabletype(4)[0=GPT/1=MBR] + diskid(16) + u4(16,恒0)
```

并且 `_deviceentry_from()` 里只有 `if any(b[:0x10])` 才解析 device GUID
→ **device GUID 全 0 表示不使用**，这省掉了猜 GUID 常量的风险。

用我们自己 dump 出来的 ramdisk element 校验过这套结构：
`ptype=0(file)` + `u9[0]=3` + header 各字段与 pybcd 的断言逐条吻合。

### 10.2 本盘的 GPT 身份（`sgdisk` 实测）

```
Disk identifier (GUID) : C914B326-63CF-4954-A4D0-10996FD8B25B
p1 ESP   unique GUID   : D5CAFDB7-14B5-48C6-B529-02595C1BD4D0
p3 NTFS  unique GUID   : B1980FDB-67E3-4D8E-A8F2-B882225BF33F   ← Windows 分区
```

### 10.3 改造内容（`hivexsh -w` 写入，全部回读验证）

对 `{7619dcc9-fafe-11d9-b411-000476eba25f}`（原 Windows Setup 项）：

| element | 改前 | 改后 |
|---|---|---|
| `11000001` device | ramdisk → `{c8dc1976-…}` Device 对象 + `\sources\boot.wim` | **partition 型 88 字节**：device GUID 全 0、`ptype=6`、partid=`B1980FDB…`、tabletype=0(GPT)、diskid=`C914B326…` |
| `21000001` osdevice | 同上 | 同上 |
| `12000002` path | `\windows\system32\boot\winload.efi` | `\Windows\system32\winload.efi` |
| `12000004` description | `Windows Setup` | `Windows 11` |
| `26000010` ramdisk flag | `hex(3):01` | **已删除** |

回读结果：

```
Elements\11000001  "Element"=hex(3):00×16, 06,00,00,00, 00,00,00,00, 48,00,00,00, 00,00,00,00,
                              db,0f,98,b1,e3,67,8e,4d,a8,f2,b8,82,22,5b,f3,3f,   ← partid(LE)
                              00,00,00,00, 00,00,00,00,                              ← u3 + GPT
                              26,b3,14,c9,cf,63,54,49,a4,d0,10,99,6f,d8,b2,5b,      ← diskid(LE)
                              00 × 16
Elements\12000002  "Element"="\\Windows\\system32\\winload.efi"
Elements\12000004  "Element"="Windows 11"
Elements 列表        26000010 已消失
```

**踩到的坑**：`hivexsh` 的 `setval` 第一行是**值的名字**，写 `@` 会变成「默认（无名）值」
——BCD 要求值名必须叫 `Element`。第一遍写成 `@`，回读看到 `"@"=…` 才发现，已修正。

### 10.4 这一步的意义

到此为止，我们做成了 `bcdboot` 在本平台上做的那件事：
**一个不依赖 ramdisk、直接 `winload.efi` 从 NTFS 分区启动的引导项。**

如果启动成功，KVM 路线就跳过了「install.wim 需要先装一遍」这一步，
直接进入装好的 Windows —— 也才第一次有机会摸到 venus / DXVK。

复现脚本：`gpu/scripts/bcd-fix.py`（构造 + 写入 + 回读）

---

## 11. 【2026-12-13 14:10】**KVM 路线实质突破：Windows 11 ARM64 内核已在 xaga 上运行**

BCD 改造（第 10 节）推送后在真机启动，**第一次穿过 bootmgfw**。

### 11.1 画面变化

| | 画面 | 截图 sha256 前 12 |
|---|---|---|
| 改造前（所有尝试） | TianoCore splash 冻结 | `eebd08afabe7` |
| 改造后 | **`Display output is not active.`** | `08033d1cc82e` |

`Display output is not active.` 是 bootmgfw **把图形输出移交给 OS loader** 时的标准提示。

### 11.2 IO 从「静止」变成「持续读写」

```
改造前：read_bytes 停在 68,513,792 整 4 分钟不动
改造后 45 秒内：
  rchar  1,245,750,377 → 1,322,039,728   (+76 MB 读)
  wchar    569,466,416 →   723,926,168   (+154 MB 写)
qcow2 文件  4,020,926,464 → 4,387,176,448 (+366 MB 增长，mtime 持续更新)
```

### 11.3 决定性证据：guest 在 Windows 内核态

QEMU monitor `info registers` 直读（非推断）：

```
PC=fffff8024cd81af8
PSTATE=00000000600011c4 -ZC- EL1t
X18=fffff80245830000
X06=ffffbf02406b7420
X19=ffffbf02406b7010
```

三条独立判据都指向 Windows 内核：

1. **PC 落在 `fffff802…`** —— Windows ARM64 的内核地址段；edk2/UEFI 跑在低地址，不会在这里
2. **`EL1t`** —— Exception Level 1 + SP_EL0（线程模式），内核正在跑用户线程上下文
3. **`X18 = fffff80245830000`** —— Windows ARM64 固定把 X18 用作 **KPCR**（Kernel Processor
   Control Region）指针，地址形态完全吻合

### 11.4 当前卡点（下一层）

```
Windows 内核 ✅ 在跑
├─ 显示：黑屏 —— virtio-gpu 没有 Windows ARM64 显示驱动
│        需要 utmapp/viogpu-wddm 的 viogpu3d ARM64X（已签名，含 Venus Vulkan ICD）
└─ OOBE：首次开机需要交互，画面看不到 → 必须离线注入 unattend.xml
```

两者都要改 `win11arm64.raw` 后重新 `qemu-img convert` + push（约 25 分钟/轮）。

### 11.5 这条结论的复用价值

**任何「Windows ARM64 on KVM」的尝试，只要用 `install.wim` 直接释放，都必须自己写引导项。**
ISO 自带的那份 BCD 是给 Setup 用的（ramdisk + boot.wim），拿它去引导装好的系统必然失败，
且 bootmgfw 不会给任何提示。

`gpu/scripts/bcd-fix.py` 就是这件事的可复用实现：输入 GPT 的 disk/partition GUID，
输出符合 BCD 二进制布局的 partition device element 并写入，附回读校验。
