# FINDING 2026-12-16（三）：virtio-gpu 启动即卡 —— 四种组合全部实测，ramfb 是唯一能进桌面的

用户手动在 guest 里确认了一条关键事实：**设备管理器里连「显示适配器」分类都没有**。
顺着这条线索查到了 QEMU 侧的真因。

---

## 0. 一句话结论

**`ramfb` 不是显卡，它是 UEFI GOP 的 framebuffer** —— 所以设备管理器里没有显示适配器，
`viogpudo.sys` 也永远没机会加载。而把它换成真正的 `virtio-gpu-pci` 后，
**Windows 在 read_bytes ≈ 1.2–1.5 GB 处卡死，四种参数组合全部复现**。

## 1. 为什么设备管理器没有「显示适配器」

```
# 当前 QEMU 进程的实际参数
$ tr '\0' ' ' < /proc/$PID/cmdline | grep -o -E "virtio-gpu[a-z-]*|ramfb"
ramfb          ← 就是这个
```

`ramfb` 是 QEMU 的「ram framebuffer」设备：**它不是一个 PCI 显示控制器**，
只是把 UEFI GOP 建立的 framebuffer 传给 guest 显示。Windows 拿到的是一块内存区域，
不是可枚举的显示适配器 → **设备管理器里不会有「显示适配器」，也不会有 PnP 设备去匹配 viogpudo.inf**。

这也解释了为什么之前离线查镜像时 `System32\drivers` 里**没有** `viogpudo.sys`：
驱动在 `DriverStore` 里躺着，但从来没有设备来要求它。

## 2. virtio-gpu-pci 四种组合的实测矩阵

统一判据：`read_bytes` 是否阶梯上涨、`utime` 增速是否下降、screendump nonblack。

| # | 固件 | 显示设备 | viogpudo 装没装 | read_bytes | 结果 |
|---|---|---|---|---|---|
| 1 | pflash 64M | **ramfb** | 未装 | 200 s 内到 **6 GB+** | ✅ **进桌面**（任务栏时钟在走） |
| 2 | pflash 64M | virtio-gpu-pci | 未装 | 卡在 **1.477 GB**，utime 几乎不动 | ❌ 卡死 |
| 3 | pflash 64M | virtio-gpu-pci | **DISM 装 oem11.inf** | 卡在 **1.198 GB** | ❌ 卡死 |
| 4 | **`-bios` 2 MB** | virtio-gpu-pci | DISM 装 | 卡在 **1.300 GB** | ❌ 卡死 |
| 5 | pflash 64M | ramfb | **DISM 装后** | 1.26 GB 只涨 7 MB/20 s、nonblack 0.0000 | ⚠️ 也变慢/黑了 |

**`ImageState` 也已排除**：第 2/3/4 次全部是 `IMAGE_STATE_UNDEPLOYABLE`（WinPE 里改的），
所以卡住不是上一轮那个 COMPLETE 问题。

**去掉 `xres/yres/edid` 也卡**（最简 `-device virtio-gpu-pci`）—— 不是参数问题。

**utime 特征的两种卡法不一样**，可以拿来区分：
- `ImageState=COMPLETE`：read 不动 + **utime 满载**（+4000/20s）= 空转
- `virtio-gpu`：read 不动 + **utime 很低**（+150/15s）= 在等某个东西（推测等 GPU 响应）

## 3. WinPE 离线操作（这轮新打通）

`gpu/scripts/woa11_winpe2.sh` 的关键点：**在设备内部循环发空格**抢 "Press any key"，
不依赖 adb（adb 在满载时不可靠）。

```sh
# 脚本里：QEMU 起来后立刻开始
for i in $(seq 1 300); do
  (echo "sendkey spc"; sleep 0.05) | busybox nc 127.0.0.1 4444 && n=$((n+1))
  sleep 0.15
done
```

实测 `successful nc rounds=299`，串口从此前必现的
`failed to start Boot0002 USB HARDDRIVE: Time out` 变成
`starting Boot0002 "UEFI QEMU QEMU USB HARDDRIVE"` → 进 WinPE（`X:\sources>`）。

**WinPE 里输入法是英文**，`sendkey` 完全可靠（对比：装好的 Windows 里中文输入法会吃字母）。

WinPE 里成功的两条：

```
reg load HKLM\OFF C:\Windows\System32\config\SOFTWARE
reg add "HKLM\OFF\Microsoft\Windows\CurrentVersion\Setup\State" /v ImageState /t REG_SZ /d IMAGE_STATE_UNDEPLOYABLE /f
reg query … → ImageState  REG_SZ  IMAGE_STATE_UNDEPLOYABLE     ← 回读确认
reg unload HKLM\OFF
```

```
dism /Image:C:\ /Add-Driver /Driver:C:\Windows\System32\DriverStore\FileRepository\viogpudo.inf_arm64_122825a949067374\viogpudo.inf
→ Installing 1 of 1 - oem11.inf: The driver package was successfully installed.
→ The operation completed successfully.
```

`dism /Remove-Driver /Driver:oem11.inf` **失败**（`problem opening the INF file … Error: 0x80070002`），
要卸载得给完整路径。这轮改用 `reg add …\Services\viogpudo /v Start /d 4` 禁服务规避。

## 4. 中文输入法这个坑（重要）

装好的 Windows 里，`sendkey` 发的字母**会被微软拼音吃掉**：

```
C:\Users\xaga>ver                                  ← Shift 切英文后立刻输入，成功
C:\Users\xaga>dxdiag /t c:\dx.txt
  → 屏幕显示 "的 兄弟 阿 哥 / 他 c:N\dx.txt"        ← 字母被转成拼音候选
C:\Users\xaga>powershell -c gwmi …
  → "power shell-\ i H2KWindow2—VideoController|"  ← 同样被吃
```

**Shift 切英文只维持一条命令**，执行完自动切回中文。
彻底解决只能离线把默认输入法改成英文，或者干脆用 WinPE（英文环境）。

## 5. 当前镜像状态（下轮接手必读）

设备 `/data/local/tmp/vm/woa11.qcow2` ≈ **27.87 GB**，状态是「被本轮改花了」：

| 改动 | 状态 |
|---|---|
| OOBE | ✅ 已完整走完（区域→键盘→命名→隐私→跨境传输），进过桌面 |
| 账户 | xaga（管理员，密码 `123456`）+ Administrator 启用；自动登录已配 |
| `ImageState` | `IMAGE_STATE_UNDEPLOYABLE`（WinPE 改，已回读） |
| **viogpudo 驱动** | ⚠️ **被 DISM 装进去了**（`oem11.inf`），服务 `Start=4` 已禁，但文件仍在 `DriverStore`/`Windows\INF` |
| 启动现状 | ramfb 下 read 只到 1.26 GB 且黑屏（比装驱动前慢很多） |

**PC 侧还有一份干净基准**：`E:\xaga-vm\woa11.qcow2` = 20,308,754,432 B
（fix6 之后、**没进过 OOBE 桌面、没装 DISM 驱动**、`ImageState=UNDEPLOYABLE`）。
如果设备那份救不回来，传这份回去重走 OOBE 是确定能到桌面的（第 1 行那次的镜像就是它的前身）。

## 6. 下轮的三条路（按性价比排序）

**路线 A：先让 ramfb 回到「能进桌面」**（最快恢复可用）
- 用 WinPE 把 DISM 装的那个驱动彻底卸掉：
  `dism /Image:C:\ /Remove-Driver /Driver:C:\Windows\INF\oem11.inf`（注意是完整路径）
- 或者直接传 `E:\xaga-vm\woa11.qcow2`（干净、无驱动）回去，重走 OOBE

**路线 B：换一个带 virtio-gpu 能用的 QEMU**（真正的解法，但要新二进制）
- 现状是 **DroidVM QEMU 10.0.2 的 virtio-gpu-pci 在 ARM64 上启动即卡**，四种组合全复现
- 候选：官方 QEMU 10.2.1 static aarch64 build、Limbo 那份 10.2.1（已验证能跑 KVM，
  设备模型里也有 `virtio-gpu-pci`），用同一个镜像 + 同一个 virtio-gpu 参数再测一次
- 这条是本轮**唯一没试过**的组合：**Limbo 的 libqemu-system-aarch64.so + virtio-gpu-pci**

**路线 C：放弃 virtio-gpu，认了 2D**
- ramfb + GOP framebuffer 能进桌面、能跑 Office/浏览器，但**没有任何 GPU 加速**，
  且目标③的 DXVK 帧率无从谈起

## 7. 本轮新增脚本

| 脚本 | 用途 |
|---|---|
| `gpu/scripts/woa11_virtio_gpu.sh` | 明确用 virtio-gpu-pci 启动（附实际参数回显，防再被 ramfb 冒充） |
| `gpu/scripts/woa11_winpe2.sh` | WinPE 启动 + 设备内自动 spam 空格抢按键 |
| `gpu/scripts/woa11_winpe.sh` | 同上的早期版本（spam 在 PC 侧，会错过窗口，保留对照） |
| `gpu/scripts/woa11_nogpu.sh` | 完全不挂 GPU，用于排除显示设备因素 |
| `gpu/scripts/woa11_bios_gpu.sh` | `-bios` 2 MB 固件 + virtio-gpu（pi 的成功配方） |

## 8. 教训

1. **确认"用的什么显示设备"要看 QEMU 的实际命令行**，不要信脚本里的默认值 ——
   我这轮就因为这个把 `ramfb` 当成了 `virtio-gpu`，白找了一轮驱动。
2. **`ramfb` ≠ 显卡**。它只是 GOP framebuffer。设备管理器没有显示适配器是**正常现象**，不是 bug。
3. **装好的 Windows 里不要指望 `sendkey` 敲命令**（中文输入法）。要自动化就走 WinPE 或离线改镜像。
4. **WinPE 的 `dism /Image:` 是改离线系统最顺手的工具**（比 `reg load` 手搓服务项靠谱）。
5. `dism /Remove-Driver` 要吃**完整 INF 路径**，`oem11.inf` 这种短名会 0x80070002。
