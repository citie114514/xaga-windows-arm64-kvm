# FINDING：Windows ARM64 在 xaga KVM 上卡在 specialize —— 平台级阻塞（已排除镜像/参数/引导）

日期：2026-12-13 晚　设备：xagapro / MT6895 / Android 15

---

## 0. 一句话

**用户自己从微软官网下的 26H1（build 26300）+ Dism++ 释放 + 注入 virtio 驱动的 VHDX，
在这台手机上（KVM）报的是同一个错误。** 这排除了镜像、释放工具、驱动注入方式全部因素。

```
Windows 安装程序
Windows 安装程序无法将 Windows 配置为在此计算机的硬件上运行。
                        [准备就绪]
```

（tesseract chi_sim OCR 从 QEMU screendump 读出的原文）

---

## 1. 完整排除矩阵

同一句话，换什么都一样：

| 变量 | 取值 | 结果 |
|---|---|---|
| 镜像来源 | 自己从 install.wim 释放（26100.1） | 同一错误 |
| | **用户官网下载 26H1 + Dism++ 释放（26300）** | **同一错误** |
| 释放方式 | wimlib-imagex apply | 同一错误 |
| | Dism++ | 同一错误 |
| 驱动 | 无 | 同一错误 |
| | C:\Drivers 拷 12 个 w11/ARM64 + unattend | 同一错误 |
| | 用户注入（Dism++ 流程） | 同一错误 |
| unattend | 无 / 最小 / 含 offlineServicing | 同一错误 |
| CPU 模型 | `-cpu max` | 同一错误 |
| | `-cpu host` | 同一错误 |
| GIC | `gic-version=3` 显式 | 同一错误 |
| SMP | 1 / 2 / 4 | 同一错误 |
| 内存 | 2048 / 4096 | 同一错误 |
| highmem | on / off | 同一错误 |
| 显示 | `virtio-gpu-pci` | 黑屏（`Display output is not active`） |
| | `ramfb` | **能出 GUI，对话框可读** |
| 磁盘 | NVMe | 同一错误 |
| 引导 | ISO 的 bootaa64.efi | 同一错误 |
| | 系统 WinSxS 的 bootmgfw（26100.9444） | 同一错误 |

---

## 2. 本轮真正修好的东西：ESP 引导

用户的 VHDX 里 **ESP 是空的**（只有 `System Volume Information`，0 个文件），
所以 UEFI 原话是：

```
BdsDxe: failed to load Boot0001 "UEFI QEMU NVMe Ctrl nvme 1" ...: Not Found
>>Start PXE over IPv4.
PXE-E16: No valid offer received.
```

### 修法（`gpu/scripts/fix-esp.sh`）

1. `qemu-img check -r all` 回放 VHDX 未提交日志（否则报
   `opened read-only, but contains a log that needs to be replayed`）
2. `qemu-nbd -c /dev/nbd0` + `partprobe` 挂载（**必须 partprobe，nbd 分区扫描不稳定**）
3. 从 ISO 取 `efi/boot/bootaa64.efi`（2,622,784 B），放到 ESP 两个默认路径：
   `\efi\boot\bootaa64.efi` 与 `\efi\microsoft\boot\bootmgfw.efi`
4. 拷模板 BCD + 字体 + `boot.stl`
5. 用 `bcd-fix.py` 把 BCD 的 default 项从 **Windows Setup(ramdisk, 需要 boot.wim)**
   改造成 **partition 型引导项**：
   - `11000001`/`21000001` → 88 字节 partition device element
     （device GUID 全 0 + `ptype=6` + partid + `tabletype=0(GPT)` + diskid）
   - `12000002` → `\Windows\system32\winload.efi`
   - `12000004` → `Windows 11`
   - 删除 `26000010`（ramdisk 标志）
6. LabConfig 写 SYSTEM hive（BypassTPMCheck / BypassSecureBootCheck / BypassRAMCheck / BypassCPUCheck）

### 一个坑：bootmgfw.efi 是 WOF 重解析点

Windows 分区里 `\Windows\Boot\EFI\bootmgfw.efi` 与 WinSxS 里的同名文件
**都是 reparse point**（`unsupported reparse tag 0x80000017`，WOF 压缩），
ntfs-3g 读不了，`cp` 报 `cannot stat`。

→ 直接用 ISO 的 `bootaa64.efi`（同代 26100.x，可直接引导 26300）。

---

## 3. 修复后进展

```
之前：BdsDxe: failed to load ... Not Found → 落 UEFI Shell / PXE
之后：UEFI logo → Windows 内核启动（PC=fffff800... EL1t）
      → 大量 IO（read 5.1 GB / write 3.0 GB，qcow2 +1 GB）
      → 中文「Windows 安装程序」对话框
```

**引导链已完整打通**，卡点后移到 specialize。

---

## 4. 结论与剩余方向

**这不是镜像、不是引导、不是参数问题。** 是 Windows 的 specialize（PnP 硬件枚举）
拒绝在这套虚拟硬件上继续。

用户报告在同一台手机的**其他配置下**曾成功进 OOBE，所以还有一处没复现到，
最可能是这两者之一：

1. **QEMU 版本/构建差异** —— 用户上次可能用的是 AtlasVM 内置的 QEMU（版本更旧、
   有 Android 专属补丁），而不是 APK 里抽出的 `libqemu-aarch64.so`。
2. **ACPI 表差异** —— 部分 AtlasVM 类项目会给 guest 打定制 ACPI（多出 TPM、电池等设备），
   Windows 的硬件检查依赖这些表。

下一步（留给后续）：

```
A. 用 AtlasVM 原版 QEMU 二进制跑同一份 VHDX，对照是否过 specialize
B. 抓 Windows 的 setupact.log / setupapi.dev.log 看具体哪个设备枚举失败
   （需要先把 OOBE 的日志目录挂出来；当前 EP 空、setupapi 不存在说明 specialize 一开始就退出）
C. 若确认是 ACPI，给 QEMU 传 -acpitable 补 TPM/电池设备
```

---

## 5. 交付脚本

- `gpu/scripts/fix-esp.sh` —— 给任何「Dism++ 释放后 ESP 空」的镜像补引导（可复用）
- `gpu/scripts/bcd-fix.py` —— BCD Setup→partition 改造，接受 disk/part GUID 参数
- `gpu/scripts/vhdx2qcow2.sh` —— VHDX → qcow2（含日志回放提示）
