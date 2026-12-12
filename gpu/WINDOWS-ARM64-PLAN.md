# Windows ARM64 guest 构建方案（2026-12-12）

> 状态：**素材已全部备齐并校验通过；构建因本机磁盘不足而暂停。**
> 本文记录已验证的事实、完整的可执行步骤、以及当前的两个硬阻断。

---

## 0. 本轮最重要的发现：Windows 侧 GPU 通路找到了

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

## 3. 当前两个硬阻断（2026-12-12 21:50 实测）

### 阻断 A：本机磁盘不足 —— 构建需要约 25 GB 临时空间

| 盘 | 可用 |
|---|---|
| C: | **2.13 GB** |
| D: | 9.88 GB |

构建峰值需求：`pkg 8.3G` + `ISODIR ~10G` + `ISO ~5G` ≈ **23 GB**
（WSL 的 ext4.vhdx 在 C:，已 42.3 GB 且无法再增长）

**已尝试且无效：**
- 清理 `C:\ProgramData\Package Cache`、Temp、回收站 → 回收 0 字节（本来就不大）
- `Dism /Online /Cleanup-Image /StartComponentCleanup` → **需要管理员权限（错误 740）**
- C: 上 `pagefile.sys` 占 **19 GB**，改小/移到 D: 可释放约 15 GB，但**需要重启**

**可行解法（按代价排序）：**
1. 以管理员身份跑 `Dism /Online /Cleanup-Image /StartComponentCleanup /ResetBase`（通常回收 3~8 GB，免重启）
2. 把 `pagefile.sys` 移到 D:（D: 设 8G，C: 设 2G）→ **释放约 15 GB**，需重启
3. 清 `D:\Administrator\Documents`（22.1 GB）或 `下载`（9.9 GB）里的旧文件
4. 把 WSL 发行版整体迁到 D:（需 D: 先有 ≥45 GB 空闲）

**清出 ≥20 GB 后，2.2 / 2.3 两步可一次跑完。**

### 阻断 B：xaga 手机离线 —— 无法真机验证

- `192.168.31.26` **ARP 无条目、全 65535 端口无监听**（实测扫描 18 秒，0 命中）
- 之前能连的 `:42855`（无线调试）已失效
- 网络里另有两台设备但不是目标机：
  - `192.168.31.78:5555` = SHARK KLE-H0（黑鲨 klein）
  - `192.168.31.228:5555` = mt5882 电视盒子

**需要在手机上确认：开机 + 连回 Wi-Fi + 重新打开「无线调试」**（重启后端口会变，
新端口需要用端口扫描重新发现）。

---

## 4. 已完成的、不依赖设备的成果

| 项 | 状态 |
|---|---|
| Windows 11 24H2 ARM64 build 26100.10251 UUP 全集 | ✅ 67/67 文件，sha1 全通过，8.3 GB |
| UUP 下载脚本（含链接过期自动重生成 + 校验） | ✅ `dl_uup2.sh`，实测一轮下完 |
| viogpu3d ARM64X 签名驱动包 | ✅ 已下载解包核对 |
| viogpudo ARM64 显示驱动包 | ✅ 已下载 |
| Windows ARM64 QEMU 启动参数 + 坑 | ✅ 见 §2.4 |
| viogpu3d 安装 + DXVK 步骤 | ✅ 见 §2.5 / §2.6 |
