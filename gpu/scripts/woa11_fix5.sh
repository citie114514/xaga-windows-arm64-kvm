#!/bin/bash
# woa11_fix5.sh <qcow2> —— 关自动登录 + 登录屏指向 xaga + 启用 Administrator 兜底
set -uo pipefail
IMG="${1:?usage: woa11_fix5.sh <qcow2>}"
modprobe nbd max_part=16 2>/dev/null
qemu-nbd -d /dev/nbd0 2>/dev/null; sleep 1
qemu-nbd -c /dev/nbd0 "$IMG"; sleep 6; partprobe /dev/nbd0 2>/dev/null; sleep 3
ntfsfix /dev/nbd0p3 2>&1 | tail -1
mkdir -p /mnt/ww
mount -t ntfs-3g /dev/nbd0p3 /mnt/ww || exit 1
touch /mnt/ww/.t && echo "RW OK" && rm -f /mnt/ww/.t || exit 1
CFG=/mnt/ww/Windows/System32/config

echo "=== 1) Winlogon: 关自动登录"
cat > /tmp/wl.reg <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon]
"AutoAdminLogon"="0"
"ForceAutoLogon"="0"
"DefaultUserName"="xaga"
"DefaultPassword"=""
"DefaultDomainName"=""
REG
printf 'y\n' | reged -I "$CFG/SOFTWARE" 'HKEY_LOCAL_MACHINE\SOFTWARE' /tmp/wl.reg 2>&1 | tail -1

echo "=== 2) OOBE: 登录屏账户改成 xaga"
cat > /tmp/oobe.reg <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE]
"DefaultAccountSAMName"="xaga"
"LaunchUserOOBE"=dword:00000000
"DefaultAccountAction"=dword:00000000
REG
printf 'y\n' | reged -I "$CFG/SOFTWARE" 'HKEY_LOCAL_MACHINE\SOFTWARE' /tmp/oobe.reg 2>&1 | tail -1

echo "=== 3) SAM: 启用 Administrator + 清空 xaga 密码"
printf '2\nq\ny\n' | chntpw -u Administrator "$CFG/SAM" 2>&1 | tail -5
printf '1\nq\ny\n' | chntpw -u xaga "$CFG/SAM" 2>&1 | tail -5

echo "=== 4) 回读 SAM"
chntpw -l "$CFG/SAM" 2>&1 | tail -8
echo "=== 5) 回读 Winlogon/OOBE"
hivexsh "$CFG/SOFTWARE" 2>&1 <<'EOS' | grep -E "AutoAdminLogon|DefaultUser|DefaultAccountSAMName|LaunchUserOOBE" | head -6
cd Microsoft\Windows NT\CurrentVersion\Winlogon
lsval
cd \Microsoft\Windows\CurrentVersion\OOBE
lsval
EOS
sync
umount /mnt/ww
qemu-nbd -d /dev/nbd0 2>&1 | tail -1
echo done
