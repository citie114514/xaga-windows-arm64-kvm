# FINDING 2026-12-16（续）：woa11 进桌面 —— 第二个根因是 `ImageState`

**结论：Windows 11 ARM64 26H1 在 xaga 的 KVM 上跑进桌面了。**
判据是任务栏时钟在走（`7:44:25` → `7:46:52`），任务栏图标全部渲染，Win+R 有响应。

最大的一条新事实：**`IMAGE_STATE_COMPLETE` 会让它卡死在黑屏；必须留在 `IMAGE_STATE_UNDEPLOYABLE`。**

---

## 1. 两个根因（都实测确认）

### 根因 A：BCD 必须用 Windows 原生生成的（上次已确认）

| 项 | 失败（0xC0000098） | 成功 |
|---|---|---|
| BCD | 20,480 B / 8 对象（ISO 模板）/ `{bootmgr}` 缺 device+path | 24,576 B+LOG / 10+ 对象 / 默认项指向 `winload.efi` |

### 根因 B：`ImageState=COMPLETE` 卡死黑屏（本轮新发现）

同一份镜像、同一条命令，只差这一个值：

| ImageState | 现象 |
|---|---|
| `IMAGE_STATE_COMPLETE` | serial 停在 389~450 B、screendump **nonblack 0.0000**、`read_bytes` 卡在 **1.2–1.5 GB** 且 20 秒涨 <1 MB、`utime` 满载 —— **空转死循环** |
| `IMAGE_STATE_UNDEPLOYABLE` | `read_bytes` 阶梯上涨 **1.3 → 2.0 → 2.4 → 2.65 GB**、`utime` 增速从 +4000/20s 降到 **+250/分钟**、**8–14 分钟后出 OOBE 区域页** |

**判别方法**：看 `read_bytes` 是否阶梯上涨 + `utime` 增速是否下降。空转时 read 几乎不动。

### 顺带排除的两个假设

- **不是显示设备**：`ramfb` / `virtio-gpu-pci` / **完全不挂 GPU** 三种配置，`read_bytes` 都停在同一个点（1.21 GB）—— 与显示无关。
- **不是 `autochk`**：`BootExecute = "autocheck autochk *"` 确实在，但 chkdsk 会持续读盘；这里 read 不动，所以不是它（上一轮的推断在这点上不成立，已修正）。

## 2. 能进桌面的完整配置

```
DroidVM QEMU 10.0.2
-machine virt -accel kvm -cpu host -smp 4 -m 4096M   + taskset f0
-drive pflash unit=0 AAVMF_CODE_64M.fd (readonly) / unit=1 AAVMF_VARS_64M.fd 副本
-drive file=woa11.qcow2,if=none,id=nv0,format=qcow2,cache=writeback,aio=threads
-device nvme,serial=win,drive=nv0                      ← Windows 自带 stornvme，免注入
-device virtio-gpu-pci,disable-legacy=on,disable-modern=off,xres=1920,yres=1080,edid=on
                                                       ← 必须 virtio-gpu（ramfb 画面会残留叠影）
-vnc 0.0.0.0:2 -display none -nodefaults
-monitor tcp:127.0.0.1:4444
```

**ramfb 的坑**：`screendump` 和 VNC 读到的都是**部分刷新的叠加帧**（OCR 会同时读出两页的内容，如「你想要如何设置此设备?」+ 辅助功能列表混在一起）。
切到 `virtio-gpu-pci` 后画面立刻干净。**镜像里已注入 viogpudo，就用 virtio-gpu。**

## 3. OOBE 实际走完的页（OCR 逐页）

```
这是正确的国家 (地区) 吗?      → Tab + Enter 有效
此键盘布局或输入法是否合适?    → Tab + Enter 有效
是否想要添加第二种键盘布局?    → 点 (652,492) 有效
在检查更新 / 正在为你做准备     → 自动
为设备命名                     → 点 (495,500)「跳过」有效
你想要如何设置此设备?          → ❌ 点卡片 / Tab / 空格 / Enter 全部无效（唯一走不过去的页）
为你的设备选择隐私设置          → 点底部「下一页」多次
同意个人数据跨境传输            → 点 (650,485)「接受」
→ 桌面（任务栏时钟 7:44:25 起走）
```

### 账户类型页怎么绕过去的

`Shift+F10` 在 OOBE 阶段能开 cmd（`C:\Windows\System32`），在里头一次写好：

```
net user xaga 123456                              ← 关键：账户已存在时这是【重设】，会重置 PasswordLastSet
net accounts /maxpwage:unlimited
reg add "...Winlogon" /v AutoAdminLogon /t REG_SZ /d 1 /f
reg add "...Winlogon" /v DefaultUserName /t REG_SZ /d xaga /f
reg add "...Winlogon" /v DefaultPassword /t REG_SZ /d 123456 /f
reg add HKLM\SYSTEM\Setup /v SetupType /d 0 /f
reg add HKLM\SYSTEM\Setup /v SystemSetupInProgress /d 0 /f
reg add HKLM\SYSTEM\Setup /v OOBEInProgress /d 0 /f
reg add HKLM\SYSTEM\Setup /v SetupPhase /d 0 /f
reg add "...\Setup\State" /v ImageState /t REG_SZ /d IMAGE_STATE_COMPLETE /f      ← 这条会害死你，见根因 B
reg add "...\OOBE" /v LaunchUserOOBE /d 0 /f
reg add "...\OOBE" /v UnattendCreatedUser /d 1 /f
reg add "...\OOBE" /v DefaultAccountAction /d 0 /f
shutdown /r /t 5
```

上次 `net user xaga 123456 /add` 建完账户立刻「密码已过期」；这次**不带 `/add` 重设**就正常。

## 4. 证据文件

| 文件 | 内容 |
|---|---|
| `gpu/2026-12-16-woa11-desktop-kvm.png` | 桌面（壁纸+任务栏），任务栏时钟 `7:44:25` |
| `gpu/2026-12-16-woa11-privacy-page.png` | 隐私设置页（OOBE 倒数第二页） |
| `gpu/2026-12-16-woa11-oobe-loading.png` | OOBE 加载中 |

serial 关键行（重启后走的是正规启动项）：

```
BdsDxe: loading  Boot0008 "Windows Boot Manager" from HD(2,GPT,6BBEE5FA-143F-4AFE-9E2B-0CE10359E728,0x8000,0x96000)/\EFI\Microsoft\Boot\bootmgfw.efi
BdsDxe: starting Boot0008 "Windows Boot Manager" from …
```

## 5. 还没做的

- **GPU 侧未验证**：本轮只到「进桌面」，没有在 guest 里跑 `dxdiag` / 看 `viogpudo.sys` 版本、也没有 `0x207 SUBMIT_3D`、没有 DXVK 帧率。
  镜像里现成有 `DriverStore\viogpu3d.inf_arm64_66584140a5cb314d`（`DriverVer 10/29/2026,100.6.101.58000`，11 文件，**这就是用户说的 0.5**）
  与 `…_d82a748c2182dc52`（`11/17/2026`，13 文件含 `vulkan_virtio_arm64.dll`）；当前生效 `oem0=10/29`、`oem1=11/17`。
- **显示后端仍是 2D**：`virtio-gpu-pci` → `viogpudo`（display-only）。要 3D 得走 dual 模式（vrend+venus）+ 让 `viogpu3d` 生效。
- 设备侧镜像：`/data/local/tmp/vm/woa11.qcow2` ≈ 20.7 GB；PC 侧基准：`E:\xaga-vm\woa11.qcow2`。

## 6. 下一轮最短路径

1. RDP 或 guest 内 VNC 进桌面（`hostfwd=tcp::3389-:3389` 已在启动参数里，但本轮启动脚本没加，需补）
2. guest 内 `dxdiag` → 记录 `viogpudo.sys` 版本 / D3D DDI / VRAM / 功能级别
3. 装 `viogpu3d v0.5`（先卸 v0.6）→ 换 `boot-win-dual.sh`（`venus=on,blob=on` + `-display egl-headless,gl=on`）→ 看 `0x207` 是否增长
4. `0x207` 有了再谈 DXVK 帧率

## 7. 纪律补充（本轮踩到的）

- **`read_bytes` 是最快的健康判据**：正常启动 200 秒内到 6 GB；空转时 20 秒涨不到 1 MB。
- **`ImageState` 改完必须核回读**，别让它悄悄回到 COMPLETE。
- **设备满载时 adb 会整段掉**（`load 13`）。用 `gpu/scripts/shots_dev.sh` 在设备内直连 monitor 截图，绕开 adb forward。
- **`ntfsfix` 是双刃**：能清脏标志让 ntfs-3g 可写，但反复跑 + 反复 `kill -9` 会制造新的不一致。
