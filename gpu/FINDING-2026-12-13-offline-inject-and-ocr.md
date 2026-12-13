# FINDING：离线路由（驱动注入 + unattend）与截图 OCR 验证管道

日期：2026-12-13　设备：xagapro / MT6895 / Android 15

---

## 1. 驱动来源核对（结论：可用，但 3D 要另找）

### virtio-win ISO

```
卷标        : virtio-win-0.1.302
DriverVer   : 07/22/2026, 100.103.104.30200
```

`w11/ARM64/` 下 **12 个驱动齐全**：

```
Balloon  NetKVM  pvpanic  viofs  viogpudo  vioinput
viomem   viorng  vioscsi  vioserial  viosock  viostor
```

**无 ARM64X 目录**，但各驱动文件本身是纯 ARM64（`viostor.sys` PE machine = 0xaa64）。

**关键限制**：`viogpudo` 是 Display-Only Driver，**只有 2D 显示，没有 3D**。

### viogpu3d（utmapp/viogpu-wddm v0.6）

```
DriverVer        : 11/17/2026, 100.6.101.58000
INF 段           : [RHEL.NTARM64.10.0...16299]      ← 原生 ARM64
硬件 ID          : PCI\VEN_1AF4&DEV_1050&SUBSYS_11001AF4&REV_01
Class            : Display
viogpu3d.sys     : ARM64（PE machine 0xaa64 实测）
```

含 3D 组件：

```
neptune_umd_arm64.dll      Neptune D3D UMD
vulkan_virtio_arm64.dll    Venus Vulkan ICD
virtio_icd.json            api_version 1.4.340, library_path .\vulkan_virtio.dll
```

INF 里注册：`HKR,, VulkanDriverName, %REG_SZ%, %13%\virtio_icd.json`

**注意**：`viogpudo` 与 `viogpu3d` 硬件 ID **相同**（都是 DEV_1050）。
viogpu3d 的 DriverVer 更新，会胜出。若只想 2D，应只放 viogpudo。

---

## 2. 离线注入结果

```
C:\Drivers\           12 个目录 / 12 个 INF / 80 个文件
C:\Windows\Panther\unattend.xml
```

BCD 改造在注入后回读仍然正确（`\Windows\system32\winload.efi`）。

---

## 3. 启动实测：首次出现 GUI，但 setup 报错

### 显示

| 配置 | 结果 |
|---|---|
| `virtio-gpu-pci` + `-smp 4` | `Display output is not active.`（黑屏） |
| `virtio-gpu-pci` + `-smp 1` | 同上 |
| **`ramfb` + `-smp 1`** | **出现 349×291 的 GUI 对话框** |
| `virtio-gpu-gl-pci` | QEMU 拒绝：`The display backend does not have OpenGL support enabled`（需 `-display ...,gl=on`） |

`virtio-gpu-gl-pci` 的报错说明：**viogpu3d 的 3D 路径需要 EGL 后端**，
当前 `-display none` 给不了，必须配 `-display egl-headless,gl=on`。

### 错误内容（tesseract OCR 读出）

```
窗口标题：Install Windows
正文    ：Windows could not start the installation process.
```

### 根因

unattend.xml 里用了 **`SkipMachineOOBE` / `SkipUserOOBE`** —— 这两项在
Windows 11 已被移除，导致 `windeploy.exe` 拒绝启动。

已改为最小化版（`gpu/scripts/unattend-win11-min.xml`）：

| 保留 | 删掉 |
|---|---|
| `offlineServicing` → `PnpCustomizationsNonWinPE` → `C:\Drivers` | `SkipMachineOOBE` |
| `specialize` → ComputerName / TimeZone | `SkipUserOOBE` |
| `oobeSystem` → HideEULAPage / HideOnlineAccountScreens / ProtectYourPC | `HideOEMRegistrationScreen` |
| 本地账户 xaga + AutoLogon | `HideWirelessSetupInOOBE` / `VisualEffects` / `FirstLogonCommands` |

### 佐证：setup 阶段确实没跑过

```
System32\drivers\ 里无 viogpu/viostor/...
Windows\INF\setupapi.dev.log  不存在
Windows\System32\winevt\Logs\ 空
Windows\Panther\ 只有 unattend.xml
```

---

## 4. 截图 OCR 验证管道（可复用）

当前会话模型无读图能力，改用 tesseract：

```bash
apt-get install -y tesseract-ocr        # 5.5.0

# PPM → 放大 3× → PNG → OCR
python3 - <<'PY'
# 读 PPM、放大、写 PNG
PY
tesseract screen_x3.png - --psm 6
```

实测效果：800×600 的对话框，3× 放大后 psm 6 能准确读出标题与正文；
对正文行裁切 8× 放大 + psm 7 可读出完整单行。

脚本：`gpu/scripts/verify-guest.sh`（启动 → 等待 → 截屏 → 放大 → OCR 一条龙）

---

## 5. 传输通道（重要：5GHz 是决定性的）

| 通道 | 实测速度 | 3.8 GB 耗时 |
|---|---|---|
| adb push @ 2.4GHz (144Mbps) | 4–5 MB/s | ~15 min |
| HTTP (busybox wget) @ 2.4GHz | 3.1 MB/s | ~20 min |
| **HTTP (busybox wget) @ 5GHz (866Mbps)** | **~39 MB/s** | **~100 s** |

5GHz 后 14 MB 文件 0.36 秒下完。

做法：PC 上 `python -m http.server 8899`，设备上
`/data/adb/ksu/bin/busybox wget -O <dst> http://<PC_IP>:8899/<file>`。

**注意**：设备切网后无线调试端口会变，mDNS 缓存会陈旧。
`gpu/scripts/adbconn.sh` 做自动发现重连（mDNS → 网段扫描 → 端口试探）。

---

## 6. 下一步

1. 用最小化 unattend 重压推送（`win11e.qcow2` 已生成，3.8 GB，`qemu-img check` 无错）
2. 启动参数固定为 `-smp 1` + `-device ramfb`（唯一能出 GUI 的组合）
3. 若 OOBE 出现 → 再切 `virtio-gpu-pci` + viogpu3d 验证 3D
4. 3D 需要 `-display egl-headless,gl=on`，且依赖宿主 virgl/venus（Mali `exportable=0` 是已知障碍）
