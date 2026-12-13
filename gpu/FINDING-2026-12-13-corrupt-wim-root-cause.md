# FINDING：specialize 失败的真因是 install.wim 损坏

日期：2026-12-13　设备：xagapro / MT6895 / Android 15

---

## 1. 症状

Windows 11 ARM64（26100.1 / 24H2，`install.wim` 直接释放）启动到内核后，
setup 在 **specialize** 阶段报：

```
Install Windows
Windows Setup could not configure Windows to run on this computer's hardware.
                        [Getting ready]
```

（用 tesseract OCR 从 QEMU screendump 读出的原文）

## 2. 排除过程（每一步都是同一错误）

| 变量 | 取值 | 结果 |
|---|---|---|
| CPU 核数 | `-smp 1` / `2` / `4` | 同一错误 |
| 内存 | `-m 2048` / `4096` | 同一错误 |
| highmem | `off` / `on` | 同一错误 |
| 驱动注入 | 有 `C:\Drivers`（12 个 w11/ARM64）/ 无 | 同一错误 |
| unattend | 含 `offlineServicing` / 只含 `oobeSystem` | 同一错误 |
| 显示 | `virtio-gpu-pci` / `ramfb` | 前者黑屏，后者出 GUI（错误内容相同） |

## 3. 真因

`wimlib-imagex apply` 打到 15% 时报：

```
Extracting file data: 1224 MiB of 8164 MiB (15%) done
[ERROR] Error reading data from WIM file
```

**`install.wim` 本身是损坏的**：文件长度看起来正确（3,520,950,655 B），
但数据在 15% 处就断了。

### 怎么坏的

当天早些时候 C: 只剩 3 GB 时，从 ISO 提取 `sources/install.wim`（3.52 GB）的过程中
磁盘写满（ENOSPC）。提取命令没有报错，但文件被截断。

**这解释了全部现象**：

- 内核能起来（内核文件在 15% 之前，完整）
- 能画出 GUI 对话框（字体/图形栈也在前面）
- 但 specialize 阶段需要 15% 之后的文件 → 装不起来
- 换任何 QEMU 参数都无效（因为根本不是参数问题）

### 同一事故还伤了 WSL

ENOSPC 之后 WSL 的 ext4 出现 I/O 错误：

```
<3>WSL ERROR: CreateProcessParseCommon:1067: getpwnam(root) failed 5
<3>WSL ERROR: ConfigUpdateLanguage:2791: fopen(/etc/default/locale) failed 5
<3>WSL ERROR: operator():650: getpwuid(0) failed 5
```

`wsl --shutdown` 后自行恢复。清理 WSL 内部（30 GB → 8.5 GB）后 vhdx 从 37.4 GB 降到 34.8 GB。

## 4. 纠正与重建

```
从已验证的 ISO 重新提取 sources/install.wim
  → wimlib-imagex verify → "install.wim" was successfully verified.

全新 GPT + ESP(300M) + MSR + NTFS
  → wimlib-imagex apply（去掉 --no-acls，保留 ACL）
  → 17786 文件，无报错
  → BCD 改造（Setup → partition 引导项）
  → LabConfig 绕 TPM
  → qemu-img convert -O qcow2 -c → 3.8 GB，check 无错
```

**这次刻意不注入驱动、不放 unattend**，作为最小基线：
NVMe + ramfb 都是 Windows 原生支持，理论上不需要 virtio 驱动就能进 OOBE。

## 5. 教训

1. **`wimlib-imagex verify` 应该是每次提取后的强制步骤**，不能只看文件大小。
   截断的 WIM 长度可能是对的。
2. **磁盘写满不会让提取命令失败**，只会静默截断。所有大文件操作前必须查 `df`。
3. 排查时「换参数无效」是一个强信号：指向输入数据本身有问题，
   而不是配置空间里还有没试到的组合。

## 6. 复现脚本

`gpu/scripts/fresh-image.sh` —— 从 ISO 到可启动 qcow2 的全流程，
含 WIM 素材复用、GPT 分区、apply（保留 ACL）、BCD 改造、LabConfig、压缩。
