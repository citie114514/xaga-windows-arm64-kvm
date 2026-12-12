# Windows ARM64 guest 构建方案（2026-12-12）

> 状态：**ISO 已构建并验证通过（4.27 GB）。** 磁盘安装待手机恢复在线。

---

## ✅ 里程碑：ISO 构建成功（2026-12-12 22:16）

| 项 | 值 |
|---|---|
| 文件名 | `26100.1_PROFESSIONAL_ARM64_EN-US.ISO` |
| 大小 | **4,265,445,376 B（4.27 GB）** |
| sha256 | `4945ebf29a3268c4cd84711cc5817be07494278238f4c6280c968f78d4f55b7d` |
| 格式 | UDF 1.02，VolumeId `26100.1_ARM64_EN-US` |
| **ARM64 UEFI 引导** | **`efi/boot/bootaa64.efi`（2,622,784 B）✅** |
| `sources/install.wim` | 3,520,950,655 B，**Index 1 = Windows 11 Professional（Edition ID `Professional`）** |
| `sources/boot.wim` | 465,806,672 B |
| 存放 | 本机 `D:\xaga-win\`；WSL `~/winbuild/standalone/converter/` |

构建命令（**已实测可跑通**）：

```bash
cd ~/winbuild/standalone/converter
./convert.sh wim ~/winbuild/pkg 0
# → 26100.1_PROFESSIONAL_ARM64_EN-US.ISO
```

### 构建前必须腾出 WSL 内部空间（关键教训）

第一次构建**失败**，报 `Error syncing data to WIM file: Input/output error` +
一串 `Bus error`。根因不是脚本，是**磁盘**：WSL 的 `ext4.vhdx` 在 C: 上，
C: 只剩 2.13 GB，vhdx 无法再增长。

清掉 WSL 内可重建的产物后一次通过：

| 删除项 | 回收 |
|---|---|
| `~/xaga-gpu/{clean,grow,ubuntu-arm64,ubuntu-fixed}.raw`、`u2510.img`、`*.raw.gz` | ~10.2 GB |
| `~/qemu-android-work`（QEMU 构建目录，可用 `SRC_PATH=~/xaga-gpu/qemu-11.1.2` 重建） | 6.0 GB |
| `~/ksrc`、`~/ndk.zip` | 1.7 GB |

WSL 内部占用 41 GB → 24 GB，构建期间峰值只到 27 GB。

> 注：删的 raw 镜像在设备 `/data/local/tmp/vm/` 上都还有正本。

---

## 1. Windows 侧 GPU 通路：viogpu3d（本轮最重要发现）

之前判断「Windows guest 没有 virtio-gpu 驱动，GPU 加速无从谈起」——**这个判断是错的**。

[`utmapp/viogpu-wddm`](https://github.com/utmapp/viogpu-wddm) **v0.6（2026-11-17 发布）** 提供了
**已签名**的 ARM64X 驱动包，其中 `viogpu3d` 是完整 WDDM 驱动，它的 INF 直接注册：

- **Neptune UMD**（`neptune_umd.dll`）作为 Direct3D 用户态驱动
- **Venus Vulkan ICD**（`virtio_icd.json` → `vulkan_virtio.dll`）作为 Vulkan 驱动

> 原话（README）：「**`viogpu3d`** is a full WDDM driver with 3D acceleration. Its INF registers
> the **Neptune** user-mode driver (`neptune_umd.dll`, Mesa's Direct3D over virtio) as the
> Direct3D UMD, and the **Venus Vulkan ICD** (`virtio_icd.json` → `vulkan_virtio.dll`) as the
> Vulkan driver.」

v0.6 的 release note 还明确写着：

> **Vulkan (Venus) works out of the box:** with the driver installed, Vulkan apps now find the
> "Virtio-GPU Venus" device without any `VK_DRIVER_FILES` override.
> **x64 Vulkan apps on Windows on Arm:** the Vulkan driver is now packaged as ARM64X, so
> x64-emulated and ARM64EC Vulkan games and apps (most Steam games, including Quake II RTX)
> can use Venus, not only native ARM64 apps.

**这打通了 Windows 侧整条链路**：

```
D3D9/10/11 应用
   ↓ DXVK（d3d9.dll / d3d11.dll 旁置）
Vulkan
   ↓ vulkan_virtio.dll（Venus ICD，ARM64X，支持 x64 模拟）
virtio-gpu（QEMU venus=on）
   ↓
宿主 Mali-G610 Vulkan
```

不需要自建 VS2022 + WDK——**直接用官方签名包**。

### 已下载并核对的驱动资产

| 文件 | 大小 | 说明 |
|---|---|---|
| `viogpu3d-arm64x-signed.zip` | 2,784,710 B | **主驱动包**（ARM64X，含 Venus ICD） |
| `viogpudo-arm64-signed.zip` | 267,581 B | 纯显示驱动（无 3D，备选） |

`viogpu3d-arm64x-signed.zip` 解包内容（实测）：

```
drivers/viogpu3d/viogpu3d.sys            225 KB   内核驱动（已签名）
drivers/viogpu3d/viogpu3d.inf              4 KB
drivers/viogpu3d/viogpu3d.cat             16 KB
drivers/viogpu3d/vulkan_virtio.dll       240 KB   Venus ICD 前置（ARM64X）
drivers/viogpu3d/vulkan_virtio_arm64.dll 1687 KB  arm64 视图
drivers/viogpu3d/vulkan_virtio_ec.dll    1498 KB  arm64ec 视图（跑 x64 应用）
drivers/viogpu3d/virtio_icd.json           <1 KB  ICD 清单
drivers/viogpu3d/neptune_umd.dll          35 KB   D3D UMD 前置（ARM64X）
drivers/viogpu3d/neptune_umd_arm64.dll  1314 KB
drivers/viogpu3d/neptune_umd_ec.dll     1353 KB
drivers/viogpu3d/neptune_umd_x86.dll    1175 KB   32 位（WOW64）
drivers/viogpu3d/vgpusrv.exe             202 KB   分辨率服务
drivers/viogpu3d/viogpuap.exe            201 KB   分辨率代理
```

---

## 1. 镜像素材：已下载并 100% 校验通过

| 项 | 值 |
|---|---|
| 版本 | **Windows 11 24H2 build 26100.10251 arm64** |
| Edition | Professional（Home 也可） |
| 语言 | en-us |
| UUP build id | `c26ea327-dda7-4514-a29c-9100063d9e48` |
| 文件数 | **67** |
| 总大小 | **8.3 GB** |
| 校验 | **sha1 全部通过：ok=67 / bad=0 / miss=0** |

位置：WSL `/home/citie/winbuild/pkg/`

### 下载踩过的坑（脚本已沉淀）

1. **`api.uupdump.net/get.php` 返回 `XML_PARSE_ERROR`** —— 该 API 端点不接受这个 build id。
   必须走网页端点 `https://uupdump.net/get.php?id=...&pack=en-us&edition=professional&aria2=2`。
2. **返回的是 aria2 清单（纯文本 URL 列表），不是 zip。** 直接 `unzip` 会报
   `End-of-central-directory signature not found`。要按 `url / out= / checksum=sha-1=` 三行一组解析。
3. **下载链接是时效签名的**：URL 里 `P1=<unix ts>`，实测有效期约 6 小时。
   第一次下载时清单是 7 小时前生成的 → **全部 67 个文件返回 403 Forbidden**，
   落地文件是 162 字节的 nginx 错误页。
   必须**重新生成清单再下**，且整批要在有效期内下完（用 aria2c 多线程）。
4. aria2c 参数（实测 8.3GB 一轮下完）：
   `--max-concurrent-downloads=6 --max-connection-per-server=4 --split=4 --min-split-size=8M`

---

## 2. 完整构建步骤（待磁盘就绪后执行）

### 2.1 前置依赖（WSL Ubuntu）

```bash
apt-get install -y php-cli php-curl php-xml php-mbstring \
                   p7zip-full wimtools cabextract chntpw aria2c genisoimage
```

> `php-curl` 缺了会报 `Call to undefined function curl_init()`；
> `cabextract` / `chntpw` 缺了 converter 会中途失败。

### 2.2 生成 ISO

```bash
cd /home/citie/winbuild/standalone/converter
./convert.sh wim /home/citie/winbuild/pkg 0
```

产物：`converter/26100.10251.260XXX-XXXX_arm64fre_client_professional_en-us.iso`（约 5 GB）

### 2.3 直接做成可启动磁盘（比走 Setup 快得多）

Windows ARM64 在 QEMU 下走 Setup 极慢（TCG 下 2~4 小时）。更快的办法是把
`professional_en-us.esd` 的 install 镜像**直接 apply 到磁盘**，再补 UEFI 引导文件：

```bash
# 1) 看 ESD 里的镜像索引
wimlib-imagex info /home/citie/winbuild/pkg/professional_en-us.esd

# 2) 造一个稀疏磁盘（表面 64G，实际只占写入量）
truncate -s 64G win11.img

# 3) 分区（GPT + ESP 300M + MSR + Windows 剩余）
#    用 sgdisk / parted 均可，ESP 必须 FAT32 且 ≥260MB
# 4) apply 镜像
wimlib-imagex apply professional_en-us.esd <index> /mnt/win --no-acls

# 5) 从 ISO 里拷 UEFI 引导文件到 ESP
#    /efi/boot/bootaa64.efi + /efi/microsoft/boot/* （BCD 需要改）
```

### 2.4 QEMU 启动参数（Windows ARM64 专用）

```bash
qemu-system-aarch64 \
  -machine virt,highmem=off \
  -accel kvm -cpu host \
  -smp 4 -m 4096 \
  -drive if=pflash,format=raw,readonly=on,file=edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=vars-win.fd \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=512M,romfile= \
  -display none -vnc :0 \
  -device qemu-xhci -device usb-kbd -device usb-tablet \
  -drive if=none,file=win11.img,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -netdev user,id=n0,hostfwd=tcp::3389-:3389 \
  -device virtio-net-pci,netdev=n0,romfile=
```

**关键点：**

- **`highmem=off` 必须加** —— Windows ARM64 的 PCI 窗口假设在 32 位空间内，
  开 highmem 会导致设备枚举失败 / 蓝屏。
- **`-cpu host` 只在 KVM 下可用**；TCG 下用 `-cpu cortex-a72`（或 `max`）。
- **内存不要超过 4G**：设备总 7.5G，给宿主留 2G 以上。
- **`blob=on` + `venus=on`** 是 viogpu3d 的 Venus ICD 能工作的前提。
- **Windows 11 要 TPM 2.0 + Secure Boot**：edk2 的 `-machine virt` 没有 TPM。
  安装时在 Setup 首屏 `Shift+F10` 调 cmd，加注册表绕过：
  ```
  reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1
  reg add HKLM\SYSTEM\Setup\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1
  reg add HKLM\SYSTEM\Setup\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1
  ```

### 2.5 装 viogpu3d（guest 内）

```
# 1) 开测试签名（驱动是测试证书签的，不是 WHQL）
bcdedit /set testsigning on
# 重启

# 2) 信任测试证书（两个存储都要）
certutil -addstore Root VirtIOTestCert.cer
certutil -addstore TrustedPublisher VirtIOTestCert.cer

# 3) 装驱动
pnputil /add-driver viogpu3d.inf /install
```

装好后设备管理器应出现 **"Red Hat VirtIO GPU 3D controller"** 且状态为 *Started*；
`vulkaninfo` 应能看到 **Virtio-GPU Venus** 设备，**无需** `VK_DRIVER_FILES`。

### 2.6 DXVK（D3D9/10/11 → Vulkan）

Windows 上 DXVK 是旁置 DLL：把 `d3d9.dll` / `d3d11.dll` / `dxgi.dll` 放到 exe 同目录。
DXVK 会走 Vulkan = `vulkan_virtio.dll` = Venus → virtio-gpu → 宿主 Mali。

> 注意：`viogpu3d` 的 INF 里 **D3D9 槽位是 `<>`（无驱动）**，dxgkrnl 会把 D3D9 交给
> `D3D9On12` 走 D3D12。所以原生 D3D9 应用能跑，但**想用 DXVK 就靠旁置 d3d9.dll 覆盖**。

---

## 3. 当前阻断（2026-12-12 22:25 更新）

### 阻断 A：~~本机磁盘不足~~ —— **已解除**

通过清理 WSL 内部可重建产物解决（见开头「构建前必须腾出 WSL 内部空间」）。
ISO 已产出并校验。

### 阻断 B：xaga 手机离线 —— 无法真机安装

- `192.168.31.26` **ARP 无条目、全 65535 端口无监听**（实测扫描 18 秒，0 命中）
- 之前能连的 `:42855`（无线调试）已失效
- 网络里另有两台设备但不是目标机：
  - `192.168.31.78:5555` = SHARK KLE-H0（黑鲨 klein）
  - `192.168.31.228:5555` = mt5882 电视盒子

**需要在手机上确认：开机 + 连回 Wi-Fi + 重新打开「无线调试」**（重启后端口会变，
新端口需要用端口扫描重新发现）。

手机回来后一条命令即可开工：

```bash
cd gpu/scripts
./win-arm64-install.sh -s <serial> --iso /d/xaga-win/26100.1_PROFESSIONAL_ARM64_EN-US.ISO
```

---

## 4. 已完成清单（不依赖设备的全部做完）

| 项 | 状态 |
|---|---|
| Windows 11 24H2 ARM64 build 26100.10251 UUP 全集 | ✅ 67/67 文件，sha1 全通过，8.3 GB |
| UUP 下载脚本（含链接过期自动重生成 + 校验） | ✅ `gpu/scripts/uup-download.sh`，实测一轮下完 |
| **Windows 11 ARM64 安装 ISO** | ✅ **4.27 GB，含 bootaa64.efi，Index 1 = Professional** |
| viogpu3d ARM64X 签名驱动包 | ✅ 已下载解包核对 |
| viogpudo ARM64 显示驱动包 | ✅ 已下载 |
| **一键安装脚本** | ✅ `gpu/scripts/win-arm64-install.sh`（建盘 + 挂 ISO + 启动 + VNC + 驱动步骤提示） |
| Windows ARM64 QEMU 启动参数 + 坑 | ✅ 见 §2.4 |
| viogpu3d 安装 + DXVK 步骤 | ✅ 见 §2.5 / §2.6 |
