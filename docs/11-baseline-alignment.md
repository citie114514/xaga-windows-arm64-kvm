# 基线对齐：上次成功的真实配置（2026-12-13 晚确认）

用户明确：**上次是真进系统、功能正常**（仓库 `images/` 有 10月6日截图：
`oobe-now.png` / `win11-boot-ok.png` / `final-1080.png` / `about-kvm-vm.png` / `cpu-z-bench.png`）。

---

## 1. 上次用的到底是什么（仓库内证据）

**不是手工 Dism++**，而是 `scripts/build-windows-vhdx.ps1` 自动流程（见 `docs/03-windows-vm.md`）：

```
[1] 挂 ISO，自动挑 ARM64 映像
[2] 建动态 VHDX + 分区：MSR(16M) + Windows(NTFS) + ESP(FAT32, 300M)
[3] dism /Apply-Image /Compact:ON          ← CompactOS，实测只占 ~10 GB
[4] bcdboot G:\Windows /s S: /f UEFI       ← 最容易漏的一步
    并校验 bootmgfw.efi 的 PE machine == 0xAA64
[5] 离线注入 LabConfig（BypassTPMCheck 等 5 项）
[6] dism /Add-Driver /Recurse              ← 成功 12 个 / 不适用 0 个
    注入后 13 个 .sys 全部 machine=0xAA64
```

**盘大小 100 GiB**（不是这次 VHDX 的 2 TiB）。

启动用 `scripts/phone/boot-win.sh`，关键参数（原文）：

```
Q=/data/data/cn.classfun.droidvm/usr/bin/qemu-system-aarch64
FW=/data/data/cn.classfun.droidvm/usr/share/droidvm/aavmf-QEMU_EFI.fd
DISK=/data/media/0/DroidVM/win.vhdx

-name win -L .../usr/share/qemu
-accel kvm -machine virt -cpu host
-smp 4,sockets=1,cores=4,threads=1 -m 4096M
-bios "$FW"
-drive file=DISK,if=none,id=nv0,format=vhdx,cache=writeback,aio=threads
-device virtio-blk-pci,drive=nv0,disable-legacy=on,disable-modern=off,bootindex=1
-netdev user,id=n0
-device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off
-device virtio-balloon-pci,disable-legacy=on,disable-modern=off
-device qemu-xhci,id=xhci
-device usb-tablet -device usb-kbd
-device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on
-serial file:SER
-vnc 127.0.0.1:0,lossy=on
-display none -nodefaults

nohup taskset f0 "$Q" "$@"      ← 绑 A78 簇，避开 big.LITTLE KVM 竞态
LD_LIBRARY_PATH=/system/lib64
```

---

## 2. 我这几天错在哪（全部已修正）

从 DroidVM APK 解出实测（`assets/prebuilts/prebuilt-arm64-v8a.7z`）：

| 项 | 上次（真） | 我用的（错） |
|---|---|---|
| QEMU | **10.0.2 / 40,115,505 B** | 11.1.2 / 53,822,968 B（自己抽的 libqemu + 打过 shim） |
| 固件 | **edk2-qemu.fd / 3,145,728 B** | edk2-aarch64-code.fd / 3,653,632 B |
| 固件加载 | **`-bios`** | `-drive if=pflash` |
| 磁盘设备 | **`virtio-blk-pci`** | NVMe（试过） |
| 磁盘格式 | **直挂 `format=vhdx`** | 转成 qcow2 |
| 显示 | **`virtio-gpu-pci,edid=on,xres/yres`** | `ramfb`（因为没有 virtio-gpu 驱动） |
| 绑核 | **`taskset f0`** | 无 |
| `-nodefaults` | **有** | 无 |
| 库路径 | **DroidVM 自己的 `usr/lib`** | 自己拼的 venus2/qemu-a64 |

---

## 3. 本轮已完成的准备

| 项 | 状态 |
|---|---|
| DroidVM APK 拉取 | ✅ 76.83 MB，`--ssl-no-revoke` 后首次即过 |
| QEMU 10.0.2 解出 | ✅ `usr/bin/qemu-system-aarch64`（已验证 `-version` 输出 10.0.2） |
| edk2-qemu.fd 解出 | ✅ 3,145,728 B |
| 依赖库解出 | ✅ `usr/lib/` 23 个 .so（含 `libslirp.so`，缺它会 `CANNOT LINK EXECUTABLE`） |
| 推到设备 | ✅ `/data/local/tmp/dvm/`（bin / fw / lib / share） |
| `vgabios-ramfb.bin` | ✅ 已从 `qemu-share` 取出（28,672 B）—— **DroidVM 的 share 里没有这个文件**，用 ramfb 必须补 |
| VHDX ESP 修复 | ✅ `win11arm.vhdx` 的 ESP 原本为空（0 文件），已补 bootaa64.efi + BCD(改造) + 字体，共 24 文件，回读 `\Windows\system32\winload.efi` |
| 一键启动脚本 | ✅ `gpu/scripts/run-kvm.sh`（`sh -n` / `dash -n` 均通过） |

---

## 4. 待办（设备本次已离线）

1. 设备重连（无线调试端口每次都变，`gpu/scripts/adbconn.sh` 会自动扫）
2. 推 `win11arm.vhdx`（23 GB）到 `/data/local/tmp/vm/win11.vhdx`
3. 推 `vgabios-ramfb.bin` 到 `/data/local/tmp/dvm/share/qemu/`（若要用 ramfb）
4. `su -c 'sh /data/local/tmp/run-kvm.sh /data/local/tmp/vm/win11.vhdx virtio'`
5. **首次启动 5~15 分钟、会自己重启一两次，绝对不要 kill**（这是 key：反复 kill 会让 specialize 半完成，之后必报 "无法将 Windows 配置为在此计算机的硬件上运行"）

---

## 5. 关于 200+ 驱动失败

`virtio-win-0.1.302` 全 ISO 有 **323 个 INF**，`w11/ARM64` 只有 **12 个**。
Dism++ 递归导入整个文件夹 → 按「架构 × OS 版本」全量尝试 → 失败 200+ 属正常（DISM 会校验并拒绝不匹配项，不会装错）。

**上次 `dism /Add-Driver /Recurse` 的输出是「成功 12 个，不适用 0 个」** —— 走的是精确的 `virtio-arm64-w11` 目录，
而不是整个 ISO。所以那 200+ 失败**不影响结果**，只是导入范围过宽。

---

## 6. 【2026-12-13 22:15】关键补充：上次用的镜像版本与截图实证

### 6.1 三张截图的 OCR 结论（本地 tesseract 5.5 + chi_sim，未外发）

`about-kvm-vm.png`（设置 → 系统 → 系统信息）：

```
本地账户 citie
显卡         ：virt-10.0
磁盘         ：100 GB
RAM          ：4.00 GB
系统类型     ：64 位操作系统
设备 ID      ：5C7020BE-8869-...-8EAB-COBA41FBAA2
```

`cpu-z-bench.png`：CPU-Z **Ver. 1.05 arm64** 完整界面（CPU / Mainboard / Memory / Graphics / About 页签 + Stress CPU 按钮）
→ **证明上次是真进桌面、系统完整可用**（不只是停在 OOBE）

`final-1080.png`：1080p 桌面截图（壁纸+图标，OCR 无法提取结构化信息）

### 6.2 三个数字推翻之前的假设

| 项 | 截图实证 | 我这次用的 | 结论 |
|---|---|---|---|
| 显卡名 | **`virt-10.0`** | ramfb / QEMU 11.1.2 | QEMU **10.0** 的 virtio-gpu 设备串，与 DroidVM APK 解出的 10.0.2 吻合 |
| 磁盘 | **100 GB** | 2 TiB | 上次是 `build-windows-vhdx.ps1` 默认 `-SizeGB 100` |
| 内存 | **4.00 GB** | 4096 MB | 一致 ✓ |

### 6.3 用户确认的基线

1. **上次是原版 ISO**（不是精简版）
2. **成功进入系统，一切功能正常**
3. QEMU 提取自 **DroidVM 的 APK**
4. 上次**还没有 AtlasVM**
5. 唯一新增变量是 **GPU 加速**

### 6.4 新增候选镜像（22H2 精简优化版，可选替代）

用户从「小白之家（AtlasVM 作者）」群里找到，来源：

- Bilibili：<https://www.bilibili.com/read/cv22000289>
- 酷安：<https://www.coolapk.com/feed/43593409>
- 远景：<https://bbs.pcbeta.com/viewthread-1960088-1-1.html>
- **原始发布页（WINOS 转载）**：<https://www.winos.me/archives/3344.html>
  - 作者标记 **【XBZJ】**（= 小白之家）
  - 下载：<https://www.123pan.com/s/ggx0Vv-nt2id>（123 云盘，免登录，**需 4 位提取码**）

镜像文件（发布页原文）：

```
Windows_11_构架[Arm64]_版本[专业版]_版本号[22621.1265.230201-0243]_语言[ZH-CN]_带更新.esd
  安装盘 3.11 GB (3,343,648,832 字节) / 释放后 9.98 GB
Windows_11_构架[Arm64]_版本[专业版]_版本号[22621.1265.230201-0243]_语言[ZH-CN]_无更新.esd
  安装盘 2.05 GB (2,211,058,628 字节) / 释放后 7.65 GB
```

**为什么这个版本值得试**（发布页列出的优化里相关的几条）：

- **跳过 OOBE 微软在线账户** ← 正好解决我们卡在 OOBE 的问题
- 禁用 Windows Defender（组件已删）、禁用系统更新
- UAC 调整为从不通知
- 保留安全中心 / 视频编辑 / 录音机 / 游戏 / 便签

**注意**：格式是 **`.esd`**（不是 `.wim`），需要用 `wimlib-imagex` 处理（本机已装，支持 LZMS 解压）。
如果 wimlib 拒绝，可先用 `dism /Export-Image /SourceIndex:N /DestinationImageFile:x.wim /Compress:max` 转成 WIM。

### 6.5 待用户补充

**123 云盘的 4 位提取码** —— 链接 `https://www.123pan.com/s/ggx0Vv-nt2id` 打开后要输入。
我试了 `nt2id` 与 `nt2i`（输入框 maxlength=4）都不通过。
