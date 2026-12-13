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
