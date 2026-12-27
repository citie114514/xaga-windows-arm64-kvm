# 基线对齐：上次成功的真实配置（2026-12-13 晚确认）

用户明确：**上次是真进系统、功能正常**（仓库 `images/` 有 10月6日截图：
`oobe-now.png` / `win11-boot-ok.png` / `final-1080.png` / `about-kvm-vm.png` / `cpu-z-bench.png`）。

---

## 1. 上次用的到底是什么（仓库内证据）

使用已有的 ARM64 磁盘。对照 [KVM 启动脚本](../gpu/scripts/run-kvm.sh) 检查以下参数。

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

## 3. 【2026-12-13 23:00】**决定性发现：DroidVM 自带的 edk2-qemu.fd 是坏的，serial 指纹逐字节吻合**

### 3.1 现象 vs issue 原文，完全一致

我这次用 DroidVM 的 `edk2-qemu.fd` + `-bios` 启动，serial 输出是：

```
ab=000 c=400 1234564
```

`issues/droidvm-2-qemu-firmware-hang.md` 第 30 行原文：

```
ab=000 c=400 1234564
```

**逐字节相同。** 这不是巧合，是同一个缺陷。

### 3.2 issue 的诊断（作者已定位根因）

`issues/droidvm-2` 的要点：

- guest 固件**从不打印自己的 banner**，serial 只有上面那 5 个 token
- **恰好一个 vCPU 100% 自旋**，其余 idle
- 同一个 `edk2-qemu.fd` 在 **crosvm** 下能正常打印
  `UEFI firmware (version built at 16:00:07 on Mar 29 2026)` → **文件本身没坏，是 QEMU 调用不匹配**
- `-bios` 换成 64 MiB pflash 对（code + vars）→ **同样 5 字节垃圾 + 同样自旋**
- 因为是固件起不来，GOP 也就没初始化 → QEMU 报 **`display output is not active`**

`issues/c78.md` 给了最终结论：**换成标准 AAVMF 就好了**。

> 我把固件换成了标准 Ubuntu/Debian AAVMF（`qemu-efi-aarch64`，`/usr/share/qemu-efi-aarch64/QEMU_EFI.fd`，3 145 728 字节），
> **其他一切保持 DroidVM 生成的不变**。同样 `-bios`、同样 `-machine virt`，只换固件：
> ```
> UEFI firmware (version 2026.05-2ubuntu2 built at 15:07:27 on Aug 26 2026)
> BdsDxe: loading Boot0002 "UEFI QEMU QEMU CD-ROM " ...
> ```

### 3.3 sha256 三方核对（本机实测）

| 文件 | 大小 | sha256 | 判定 |
|---|---|---|---|
| DroidVM `edk2-qemu.fd` | 3,145,728 | `ca5800d2328d8f4ecea41a329a454b48acd62854a1c4ce20237f38a601a9a002` | **坏（自旋）**，与 issue 第 19 行**完全一致** |
| 本机 `QEMU_EFI.fd`（qemu-efi-aarch64 2025.11-3ubuntu7.4） | 2,097,152 | `6d5ecca67c69259edcca216312edba4526b4a24b63348275e858fc7647110fd5` | 标准 AAVMF，`-bios` 格式 ✅ |
| `AAVMF_CODE.no-secboot.fd` | 67,108,864 | `8551bcd0176bbf01a0bd7570aa87b802d61cd2076931719a6f43647f397c174a` | pflash 格式（64 MiB） |

**注意**：issue 里的「3,145,728 字节标准 AAVMF（2026.05-2ubuntu2）」是较老 Ubuntu 的 `-bios` 版布局；
本机 Ubuntu resolute 的 qemu-efi-aarch64 已改为 **2,097,152 字节**。两者都是标准 AAVMF，
大小不同但都是 `-bios` 可用格式。**关键不是字节数，是别用 DroidVM 那个 build。**

### 3.4 这条发现改写了之前的结论

之前我把 `Display output is not active` 归因为「缺 viogpu 驱动」，**这个判断需要修正**：

```
DriverStore 实测（用 qcow2 副本检查）：
  viogpudo.inf_arm64_122825a949067374   ✅ 在
  viogpudo.inf_arm64_d2a29f252d2d6a05   ✅ 在（两个版本都在）
  viostor.inf_arm64_*  vioscsi.inf_arm64_*  balloon/netkvm/viofs  ✅ 都在
  DriverStore 总条目 435

System32\drivers 实测：
  balloon.sys  vioscsi.sys  viostor.sys   ✅
  viogpudo.sys                            ❌ 不在
```

驱动在仓库里但没加载到 `drivers/` —— 但**这不必然是 PnP 没跑**，
更可能是：**固件根本没起来 → guest 从未执行到能枚举 PnP 的阶段**。

所以正确的因果链是：

```
坏固件 → 固件自旋、GOP 未初始化
       → QEMU 报 "display output is not active"
       → guest 从未真正启动
       → specialize 从未执行
       → viogpudo.sys 从未加载
```

**换标准 AAVMF 是第一步，而且是必须先做的一步。**
