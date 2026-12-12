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