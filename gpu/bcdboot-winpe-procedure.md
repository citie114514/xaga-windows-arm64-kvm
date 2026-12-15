# WinPE 内用 bcdboot 重建 UEFI 引导（手动步骤）

前置：设备上已有 `win11.iso`（WinPE 来源）和目标盘（已转 qcow2）。
设备脚本：`sh /data/local/tmp/boot-win-fixboot.sh <disk.qcow2> qcow2`
（NVMe 挂目标盘 + USB 挂 ISO + ramfb 显示，VNC :2 → adb forward tcp:5903 tcp:5902）

## 1. 进 WinPE 的命令行
- 开机「Press any key to boot from CD or DVD」时立刻连发 `sendkey spc`（qmon.py）
- 进入 Windows 11 Setup 首屏后按 **Shift+F10** 打开 `X:\sources>` 命令行

## 2. 找盘并分配盘符
```
diskpart
list disk
select disk 0
list partition
```
（Disk 0 通常是 NVMe 目标盘；按 `list partition` 看大小/类型：ESP 约 300MB、MSR 16MB、Windows 其余）
```
select partition 1
assign letter=S
select partition 3
assign letter=W
exit
```
若盘符不同，用 `list volume` 核对。

## 3. bcdboot 重建引导（关键，替代 hivexsh 改 BCD）
```
bcdboot W:\Windows /s S: /f UEFI /v
```
预期：`Boot files successfully created.` / `Successfully created boot files`

## 4. 核对
```
dir S:\EFI\Microsoft\Boot
bcdedit /store S:\EFI\Microsoft\Boot\BCD /enum
```
应看到 `Windows Boot Manager`（{bootmgr}）与 `Windows Boot Loader`（指向 `\Windows\system32\winload.efi`）。
确认 `S:\EFI\Boot\bootaa64.efi` 存在、`S:\EFI\Microsoft\Boot\bootmgfw.efi` 存在。

## 5. 收尾
```
wpeutil shutdown
```
（或直接 `kill` QEMU），然后改用 `boot-win-verify.sh <disk> qcow2 ramfb|virtio` 启动验证。

## 纪律
- 不再用 hivexsh 改 ISO 模板 BCD（上次 0xC0000098 / "File is not system store" 的根源）
- 不改用户还原好的分区布局与已有数据；LabConfig 只往 SYSTEM\Setup\LabConfig 写 4 个 Bypass 值
