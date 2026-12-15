# FINDING 2026-12-16：woa11.vhdx → qcow2 启动成功，specialize 通过（不再 0xC0000098）

结论先行：**上次 0xC0000098 的根因确认是 BCD —— 用 hivexsh 把 ISO 模板改成引导项。
这次用 woa11.vhdx 里 Windows 自己生成的 BCD（{bootmgr} 带 device+path、默认项指向
winload.efi），specialize 一次通过，完整走完了 OOBE。**

---

## 0. 输入

用户交付：`C:\xaga-win\woa11.vhdx` = 24,599,592,960 B（22.9 GiB 文件 / 200 GiB 虚拟），
已注入 virtio 驱动（用户说"注入了 0.5 的驱动"）。

```
qemu-img info: format=vhdx  virtual size 200 GiB  disk size 22.9 GiB  cluster 32 MiB
GPT: p1 MSR 16 MiB / p2 ESP 300 MiB (EF00) / p3 NTFS 199.7 GiB
Disk GUID B99F0D4E-8A23-4EF1-A471-7044214D2865
```

### 0.1 与上次失败镜像的关键差异（这是根因证据）

| 项 | win11clean（上次失败） | **woa11.vhdx（这次成功）** |
|---|---|---|
| ESP\EFI\Microsoft\Boot\BCD | 20,480 B | **24,576 B + BCD.LOG/LOG1/LOG2 + BOOTSTAT.DAT** |
| BCD 对象数 | **8（= ISO 模板原样）** | **10+**（含 {16fd92b8/b9} Resume/Loader、{1afa9c49} 等） |
| {bootmgr} 的 Elements | 12000004/12000005/14000006/**23000003**/24000001/25000004 —— **无 11000001、无 12000002** | 同样 9 项，**含 11000001(device) + 12000002(path)** |
| 默认项 | {default} → Windows Setup / ramdisk（要 boot.wim） | **{16fd92b9-f8a4-11f1-b989-4ccc6afde0f0} → "Windows 11" / `\Windows\system32\winload.efi`** |
| bootmgr device | 无 | `hex: ptype=6 partid=6BBEE5FA-143F-4AFE-9E2B-0CE10359E728 diskid=4F59C802-BCF2-4F59-9D3F-AB29F96F8D26` |

→ 上次的 BCD 是我用 `bcd-fix.py` 从 ISO 模板改出来的半成品；这次是 Windows
（dism/bcdboot 或 Dism++）原生生成，结构完整。**specialize 的 `Sysprep_Online_Specialize_Bcd`
认的就是这个完整性。**

## 1. qcow2 压制（保持原分区布局）

```
# 设备上（qemu-img 11.1.2 aarch64，/data/local/tmp/x86/qemu-img）
qemu-img convert -O qcow2 -t none -T none woa11.vhdx woa11.qcow2
→ 20,308,754,432 B（18.9 GiB），rc=0，qemu-img check: No errors were found
```

- **不重新分区、不改 GPT、不动已有数据**；qcow2 只是容器格式转换。
- 期间踩的坑：WSL 侧 `/` 变只读（`emergency_ro`）导致转换中途 I/O error；
  `wsl --shutdown` 后恢复。C 盘只剩 4 GB，最终放在 `E:\xaga-vm\woa11.qcow2`。

## 2. 引导与启动

### 2.1 启动参数（NVMe + ramfb，DroidVM QEMU 10.0.2）

```
taskset f0 qemu-system-aarch64 -machine virt -accel kvm -cpu host -smp 4 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=AAVMF_CODE_64M.fd \
  -drive if=pflash,format=raw,unit=1,file=vars-woa.fd \
  -drive file=woa11.qcow2,if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device qemu-xhci -device usb-tablet -device usb-kbd -device ramfb \
  -serial file:win-serial.log -vnc 0.0.0.0:2,lossy=on -display none -nodefaults \
  -monitor tcp:127.0.0.1:4444
```

### 2.2 serial 实测

```
UEFI firmware (version 2025.11-3ubuntu7.4 built at 12:58:05 on Oct  8 2026)
BdsDxe: loading  Boot0002 "UEFI QEMU NVMe Ctrl win 1" from PciRoot(0x0)/Pci(0x1,0x0)/NVMe(0x1,…)
BdsDxe: starting Boot0002 "UEFI QEMU NVMe Ctrl win 1" from …
```

重启后（Windows 自己在 OOBE 阶段写了 UEFI 变量）：

```
BdsDxe: loading  Boot0008 "Windows Boot Manager" from HD(2,GPT,6BBEE5FA-143F-4AFE-9E2B-0CE10359E728,0x8000,0x96000)/\EFI\Microsoft\Boot\bootmgfw.efi
BdsDxe: starting Boot0008 "Windows Boot Manager" from …
```

**这是文档 §13 说的关键条件：走正规 Windows Boot Manager 启动项，而不是 fallback Boot0002。**

### 2.3 画面（ramfb，VNC）

| 阶段 | OCR / 证据 |
|---|---|
| 固件 | TianoCore logo（nonblack 0.03） |
| Windows 启动 | **请稍等** → nonblack 1.0000 |
| OOBE 区域 | **这是正确的国家 (地区) 吗?** + 阿尔巴尼亚/阿尔及利亚/阿富汗 |
| OOBE 键盘 | **此键盘布局或输入法是否合适?** / **是否想要添加第二种键盘布局?** |
| 更新检查 | **在检查更新** → **正在为你做准备。** |
| 欢迎 | **欢迎** |
| 许可协议 | **请查看许可协议** + 微软软件许可条款 |
| 设备命名 | **为设备命名** / **跳过** |
| 账户类型 | **你想要如何设置此设备?** 个人使用 / 工作或学校 |
| MS 登录 | **让我们来添加你 Microsoft 帐户** / 电子邮件、电话或 Skype |

→ **specialize 全程无 `0xC0000098`、无 `File is not system store`。**
这正是本次与上次最硬的对照。

## 3. OOBE 交互（这次打通了鼠标）

qmon.py 的 sendkey 只能做 Tab/Enter，OOBE 的多卡片页面点不动。
新写 `C:\xaga-win\vncclick.py`（RFB 3.8 发 PointerEvent，绝对坐标）后全部可点：

```
python vncclick.py 127.0.0.1 5903 <x> <y> 1
# adb forward tcp:5903 tcp:5902
```

定位按钮的可靠办法：**扫蓝色像素**（Windows 11 主按钮 #0067C0 附近）
`b>150 and b-r>60 and b-g>30 and g<160` → 聚成一行即按钮位置；
再配合 `tesseract ... tsv` 拿文字 bounding box。

各屏有效坐标（800×600）：
- 键盘布局/许可协议：右下按钮 **(652, 492)**
- 设备命名「跳过」：**(495, 500)**
- 账户类型「个人使用」卡片：**没能点动**（见 §5）

## 4. 绕过 MS 账户 / 建本地账户

### 4.1 BypassNRO（有效）

OOBE 的 MS 账户页按 **Shift+F10** 开 cmd（在 OOBE 阶段有效）：

```
reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f
→ 操作成功完成
shutdown /r /t 3
```

回读：`"BypassNRO"=dword:00000001`

### 4.2 直接建账户（有效）

```
net user xaga 123456 /add                          → 命令成功完成
net localgroup administrators xaga /add            → 命令成功完成
reg add HKLM\SYSTEM\Setup /v SetupType /t REG_DWORD /d 0 /f            → 操作成功完成
reg add HKLM\SYSTEM\Setup /v SystemSetupInProgress /t REG_DWORD /d 0 /f → 操作成功完成
reg add HKLM\SYSTEM\Setup /v OOBEInProgress /t REG_DWORD /d 0 /f        → 操作成功完成
reg add "HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon" /v AutoAdminLogon /t REG_SZ /d 1 /f   → ok
reg add "...Winlogon" /v DefaultUserName /t REG_SZ /d xaga /f           → ok
reg add "...Winlogon" /v DefaultPassword /t REG_SZ /d 123456 /f         → ok
```

guest 版本：`Microsoft Windows [版本 10.0.26300.9457]`（**26H1**）。

### 4.3 卡点：`此账户的密码已过期。`

`net user /add` 的默认策略让密码立即过期。离线修（见 §5）。

## 5. 离线修（在 PC 的 WSL 里挂 qcow2）

**必做前置**：`ntfsfix /dev/nbd0p3` —— 否则 ntfs-3g 因 dirty 回退只读，
`reged`/`chntpw` 全部报 OK 但**实际不落盘**（本次先踩了一次，白改一轮）。

```
ntfsfix /dev/nbd0p3                    → NTFS partition was processed successfully
mount -t ntfs-3g /dev/nbd0p3 /mnt/ww
```

| 改动 | hive | 回读 |
|---|---|---|
| `Setup`: CmdLine="", SetupType=0, SystemSetupInProgress=0, OOBEInProgress=0, SetupPhase=0 | SYSTEM | 全部 0 |
| `Setup\State`: ImageState = IMAGE_STATE_COMPLETE | SOFTWARE | ✓ |
| `Lsa`: LimitBlankPasswordUse = 0 | SYSTEM | ✓ |
| `OOBE`: **LaunchUserOOBE = 0**、DefaultAccountSAMName = "xaga"、DefaultAccountAction = 0 | SOFTWARE | ✓ |
| `Winlogon`: AutoAdminLogon=0、DefaultUserName=xaga、DefaultPassword="" | SOFTWARE | ✓ |
| SAM: `chntpw -u xaga` 选 1 清空密码 | SAM | xaga 变 **`*BLANK*`** |
| SAM: `chntpw -u Administrator` 选 2 解锁启用 | SAM | Administrator 从 `dis/lock` → **空**（已启用） |

**关键发现**：`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE` 里原本是
```
"DefaultAccountSAMName"="defaultuser0"
"DefaultAccountAction"=dword:00000001
"LaunchUserOOBE"=dword:00000001
```
`LaunchUserOOBE=1` 就是登录屏一直显示 `defaultuser0` 的原因；改成 0 + SAMName=xaga 才切过来。

## 6. 当前状态与剩余问题

- ✅ 压制：`woa11.qcow2` 18.9 GiB，`qemu-img check` 无错
- ✅ 引导：serial 出现 `Boot0008 "Windows Boot Manager"`；BCD 由 Windows 生成
- ✅ **specialize 通过**（完整 OOBE 到 MS 账户页，无 0xC0000098）
- ✅ 账户：xaga（管理员，密码空）、Administrator（已启用，密码空）
- ⚠️ **登录未完成**：`net user /add` 的密码过期策略已修，但空密码自动登录失败
  （login screen 仍报「用户名或密码不正确」）；最后一步是空密码交互登录能否通过
- ⚠️ 设备在高负载下反复掉 adb（`load average 13.6`），每次验证被中断

## 7. 下一步（下轮）

1. 设备空闲时启动，锁屏点一下 → 登录屏应显示 **xaga** → 空密码直接回车
2. 若空密码交互登录仍被拒：改用 `chntpw` 无法设密码，需换工具
   （`samdump2`+`pwdump` 反向不可行；可考虑在 guest 里用 WinRE 的 `net user`，
   或干脆让 OOBE 走完「离线账户」路径 —— BypassNRO 已生效，MS 登录页应有
   「我没有 Internet」→「继续受限设置」）
3. 进系统后：`viogpu3d v0.5`（DriverStore 里 `viogpu3d.inf_arm64_66584140a5cb314d`，
   `DriverVer 10/29/2026,100.6.101.58000`，11 文件；v0.6 是 `…_d82a748c2182dc52`，
   `11/17/2026`，13 文件含 `vulkan_virtio_arm64.dll`；当前生效 oem0=10/29、oem1=11/17）
4. dual 模式（vrend+venus）验证 `0x207` 增长 → DXVK 帧率

## 8. 附：驱动清单（woa11.vhdx 实测）

DriverStore 里两套：`balloon / netkvm / pvpanic / viogpudo(07/22/2026,100.103.104.30200) /
vioinput / viomem / viorng / vioscsi / viostor / viogpu3d(两版)`。
`System32\drivers` 已落位：`balloon.sys pvpanic.sys vioinput.sys viorng.sys vioscsi.sys viostor.sys`
（**viogpudo.sys / viogpu3d.sys / netkvm.sys 不在 drivers/，等 PnP 阶段加载**）。
## 9. 设备稳定性与截图通道（本轮新增）

### 9.1 adb 会反复掉线

QEMU 4 核满载时 `load average ~13`（8 核机器），adbd 被 OOM/调度挤掉：

```
$ adb -s 192.168.31.26:5555 shell
error: closed
adb.exe: device offline
```

表现：`adb devices` 显示 device，但紧接着 `shell` 立刻 closed；
`adb forward tcp:4444` / `tcp:5903` 也在几分钟后失效（`ConnectionRefusedError: 10061`）。
**用 `for` 循环重试 3–4 次能挤进去一次**，但单条命令必须短。

### 9.2 绕过 adb forward 截图（本轮解法）

`gpu/scripts/shots_dev.sh` 在**设备内部**直连 QEMU monitor 截图，完全不依赖 forward：

```sh
#!/system/bin/sh
BB=/data/adb/ksu/bin/busybox
N="${1:-shot}"; OUT=/data/local/tmp/vm/${N}.ppm
rm -f "$OUT"
(echo "screendump $OUT"; sleep 3) | $BB nc 127.0.0.1 4444 >/dev/null 2>&1
[ -f "$OUT" ] && { echo "OK $OUT $(stat -c %s $OUT)"; chmod 666 "$OUT"; } || echo "FAIL"
```

用法 `su -c "sh /data/local/tmp/shots_dev.sh q1"` → 再 `adb pull` 那一个 ppm。

## 10. 未解决：fix5 之后的一次启动卡在黑屏

- `qemu-img check woa11.qcow2` → **No errors were found**（20,417,347,584 B）
- serial 停在 389 B（固件 banner + `Boot0002 … starting`），之后无输出
- `screendump` nonblack **0.0000**（全黑）
- `read_bytes` 1.33 GB → 1.61 GB / 10 分钟，`utime +1087/5s`（CPU 满载但几乎不读盘）

对比：**成功到锁屏的那次**，200 秒内 `read_bytes` 已到 6.7 GB。

判断（未证实）：多次 `ntfsfix`（清 $LogFile）+ 多次非正常关机，让 NTFS 处于需要
chkdsk 的状态；chkdsk 期间画面黑、CPU 忙、盘读得慢。已重新启动并留足时间观察。

**下一轮优先验证顺序**：
1. 等 ≥15 分钟看是否 chkdsk 完成并出现锁屏
2. 若仍黑：改用 `-smp 2 -m 3072` 降负载再试（排除资源挤压）
3. 若还黑：把 `Setup\SetupPhase` / `ImageState` 改回 OOBE 态，重新走一遍 OOBE，
   这次在 MS 账户页直接用 BypassNRO 的「我没有 Internet → 继续受限设置」建离线账户
   （比 net user + 离线清密码更干净）
## 11. 黑屏真因：`autocheck autochk *` 在跑 chkdsk（不是卡死）

离线读 `SYSTEM\ControlSet001\Control\Session Manager`：

```
"BootExecute" = hex(7):61,00,75,00,74,00,6f,00,63,00,68,00,65,00,63,00,6b,00,
                      20,00,61,00,75,00,74,00,6f,00,63,00,68,00,6b,00,20,00,2a,00,00,00
                          → "autocheck autochk *"
"AutoChkTimeout" = 0x00000008
```

**这就是那次「10 分钟只读 1.6 GB、全黑、CPU 满载」的原因**：NTFS 脏标志被置上
（本轮多次 `kill -9` QEMU + 多次 `ntfsfix` 造成），内核在 Session Manager 阶段
跑 `autochk`，扫整个 20 GB 卷。autochk 期间画面本来就黑、CPU 忙、盘按元数据顺序慢慢读。

所以那不是死循环，也不是 fix5 改坏了什么 —— **是耐心问题**。上一次只等了 10 分钟，
对一个 20 GB、又是 qcow2 叠加的设备侧存储来说不够。

### 11.1 处置

- **正解**：让它跑完一次。启动后不要 kill，留 ≥30 分钟；autochk 完成后会正常进登录屏，
  且脏标志被清掉，之后每次启动都恢复正常速度。
- **不要**离线删 `BootExecute` —— 那只是跳过检查，文件系统不一致会留着，后患更大。

### 11.2 顺带核对到的镜像状态（E:\xaga-vm\woa11.qcow2，20,308,754,432 B）

```
SYSTEM\Setup         : CmdLine="" SetupType=0 SystemSetupInProgress=0 OOBEInProgress=0 SetupPhase=0
SOFTWARE Setup\State : ImageState = IMAGE_STATE_COMPLETE
SOFTWARE OOBE         : DefaultAccountSAMName=xaga  LaunchUserOOBE=0  DefaultAccountAction=0  BypassNRO=1
Winlogon              : AutoAdminLogon=0  DefaultUserName=xaga  DefaultPassword=""
SAM                   : Administrator(已启用) / defaultuser0 / xaga(*BLANK*)
ESP                   : \EFI\Boot\bootaa64.efi 3,120,480 B + \EFI\Microsoft\Boot\bootmgfw.efi + BCD 32,768 B
```
