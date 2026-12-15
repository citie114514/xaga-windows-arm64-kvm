#!/bin/bash
# woa11_fix6.sh <qcow2> —— 让 defaultuser0 也能空密码登录（兜底方案）
# 同时把 ImageState 从 COMPLETE 改回 UNDEPLOYABLE（怀疑它触发黑屏）
set -uo pipefail
IMG="${1:?usage: woa11_fix6.sh <qcow2>}"
modprobe nbd max_part=16 2>/dev/null
qemu-nbd -d /dev/nbd0 2>/dev/null; sleep 1
qemu-nbd -c /dev/nbd0 "$IMG"; sleep 6; partprobe /dev/nbd0 2>/dev/null; sleep 3
ntfsfix /dev/nbd0p3 2>&1 | tail -1
mkdir -p /mnt/ww
mount -t ntfs-3g /dev/nbd0p3 /mnt/ww || exit 1
touch /mnt/ww/.t && echo "RW OK" && rm -f /mnt/ww/.t || exit 1
CFG=/mnt/ww/Windows/System32/config

echo "=== 1) 清空 defaultuser0 密码"
printf '1\nq\ny\n' | chntpw -u defaultuser0 "$CFG/SAM" 2>&1 | tail -4

echo "=== 2) 再清一次 xaga（防丢）"
printf '1\nq\ny\n' | chntpw -u xaga "$CFG/SAM" 2>&1 | tail -4

echo "=== 3) ImageState 回 UNDEPLOYABLE"
cat > /tmp/st.reg <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Setup\State]
"ImageState"="IMAGE_STATE_UNDEPLOYABLE"
REG
printf 'y\n' | reged -I "$CFG/SOFTWARE" 'HKEY_LOCAL_MACHINE\SOFTWARE' /tmp/st.reg 2>&1 | tail -1

echo "=== 4) OOBE 保持 defaultuser0 为默认账户"
cat > /tmp/oo.reg <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE]
"DefaultAccountSAMName"="defaultuser0"
"DefaultAccountAction"=dword:00000000
"LaunchUserOOBE"=dword:00000000
"BypassNRO"=dword:00000001
REG
printf 'y\n' | reged -I "$CFG/SOFTWARE" 'HKEY_LOCAL_MACHINE\SOFTWARE' /tmp/oo.reg 2>&1 | tail -1

echo "=== 5) Winlogon 关自动登录（手工登）"
cat > /tmp/wl.reg <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon]
"AutoAdminLogon"="0"
"ForceAutoLogon"="0"
REG
printf 'y\n' | reged -I "$CFG/SOFTWARE" 'HKEY_LOCAL_MACHINE\SOFTWARE' /tmp/wl.reg 2>&1 | tail -1

echo "=== 6) 回读"
chntpw -l "$CFG/SAM" 2>&1 | tail -8
hivexsh "$CFG/SOFTWARE" 2>&1 <<'EOS' | head -4
cd Microsoft\Windows\CurrentVersion\Setup\State
lsval
EOS
sync
umount /mnt/ww
qemu-nbd -d /dev/nbd0 2>&1 | tail -1
echo done
