#!/bin/bash
# fresh-image.sh —— 从 install.wim 重新释放一份【全新干净】的 Win11 ARM64 镜像
# 只做两件事：apply + BCD 改造。不注入驱动、不放 unattend —— 最小基线。
set -euo pipefail

ISO=/mnt/c/xaga-win/win11.iso
W=/home/citie/winbuild/w11fresh
IMG=$W/win11clean.raw
OUT=/mnt/c/xaga-win/win11clean.qcow2
SIZE=64G
IDX=1

mkdir -p "$W"; cd "$W"

echo "===== 1) 取素材 ====="
if [ ! -f install.wim ]; then cp /home/citie/winbuild/w11work/install.wim . ; fi
if [ ! -d efi ]; then cp -r /home/citie/winbuild/w11work/efi . ; fi
ls -la install.wim | awk '{print "  wim", $5}'

echo "===== 2) 全新稀疏盘 + GPT ====="
rm -f "$IMG"; truncate -s "$SIZE" "$IMG"
parted -s "$IMG" mklabel gpt
parted -s "$IMG" mkpart ESP fat32 1MiB 301MiB
parted -s "$IMG" set 1 esp on
parted -s "$IMG" mkpart MSR 301MiB 317MiB
parted -s "$IMG" mkpart primary ntfs 317MiB 100%

echo "===== 3) 格式化 ====="
LOOP=$(losetup -f --show -P "$IMG"); echo "  loop=$LOOP"
cleanup(){ umount /mnt/fw 2>/dev/null||true; umount /mnt/fe 2>/dev/null||true; losetup -d "$LOOP" 2>/dev/null||true; }
trap cleanup EXIT
mkfs.vfat -F32 -n SYSTEM "${LOOP}p1" >/dev/null
mkfs.ntfs -Q -F -L Windows "${LOOP}p3" >/dev/null
mkdir -p /mnt/fw /mnt/fe
mount "${LOOP}p3" /mnt/fw
mount "${LOOP}p1" /mnt/fe

echo "===== 4) 释放 install.wim（不带 --no-acls，保留 ACL）====="
date +%H:%M:%S
wimlib-imagex apply install.wim "$IDX" /mnt/fw
date +%H:%M:%S

echo "===== 5) BCD 改造（Setup → partition 引导项）====="
DISK_GUID=$(sgdisk -p "$IMG" 2>/dev/null | awk '/Disk identifier \(GUID\)/{print $4}')
PART3_GUID=$(sgdisk -i 3 "$IMG" 2>/dev/null | awk '/Partition unique GUID/{print $4}')
echo "  disk=$DISK_GUID  p3=$PART3_GUID"
cp efi/microsoft/boot/bcd /mnt/fe/efi_tmp_bcd 2>/dev/null || true
mkdir -p /mnt/fe/efi/boot /mnt/fe/efi/microsoft/boot
BMGFW=/mnt/fw/Windows/Boot/EFI/bootmgfw.efi
[ -f "$BMGFW" ] && { cp "$BMGFW" /mnt/fe/efi/boot/bootaa64.efi; cp "$BMGFW" /mnt/fe/efi/microsoft/boot/bootmgfw.efi; echo "  bootmgfw=$(stat -c%s $BMGFW)"; }
cp efi/microsoft/boot/bcd /mnt/fe/efi/microsoft/boot/bcd
cp -r efi/microsoft/boot/fonts /mnt/fe/efi/microsoft/boot/ 2>/dev/null || true
cp efi/microsoft/boot/boot.stl /mnt/fe/efi/microsoft/boot/ 2>/dev/null || true

python3 - "$DISK_GUID" "$PART3_GUID" /mnt/fe/efi/microsoft/boot/bcd <<'PY'
import struct, subprocess, sys, os
disk_guid, part_guid, bcd = sys.argv[1], sys.argv[2], sys.argv[3]
def guid_le(s):
    p=s.split('-')
    return (struct.pack('<I',int(p[0],16))+struct.pack('<H',int(p[1],16))+
            struct.pack('<H',int(p[2],16))+bytes.fromhex(p[3]+p[4]))
KEY=r'\Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}'
def partdev():
    payload = guid_le(part_guid)+struct.pack('<I',0)+struct.pack('<I',0)+guid_le(disk_guid)+b'\x00'*16
    return b'\x00'*16 + struct.pack('<IIII',6,0,0x10+len(payload),0) + payload
dev=partdev(); assert len(dev)==88
hx='hex:3:'+','.join('%02x'%b for b in dev)
lines=[]
for e in ('11000001','21000001'):
    lines += ['cd %s\\Elements\\%s'%(KEY,e),'setval 1','Element',hx]
lines += ['cd %s\\Elements\\12000002'%KEY,'setval 1','Element','string:\\Windows\\system32\\winload.efi']
lines += ['cd %s\\Elements\\12000004'%KEY,'setval 1','Element','string:Windows 11']
lines += ['commit']
open('/tmp/fix.hivexsh','w').write('\n'.join(lines)+'\n')
open('/tmp/del.hivexsh','w').write('cd %s\\Elements\\26000010\ndel\ncommit\n'%KEY)
for f in ('/tmp/fix.hivexsh','/tmp/del.hivexsh'):
    r=subprocess.run(['hivexsh','-w',bcd],stdin=open(f),capture_output=True,text=True)
    print('  %s rc=%d %s'%(os.path.basename(f),r.returncode,r.stderr.strip()[:80]))
PY

echo "  --- 回读 ---"
hivexsh /mnt/fe/efi/microsoft/boot/bcd <<'EOS' 2>&1 | head -2
cd \Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}\Elements\12000002
lsval
EOS

echo "===== 6) LabConfig 绕 TPM ====="
cat > /tmp/lab.reg <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\SYSTEM\Setup\LabConfig]
"BypassTPMCheck"=dword:00000001
"BypassSecureBootCheck"=dword:00000001
"BypassRAMCheck"=dword:00000001
"BypassCPUCheck"=dword:00000001
REG
printf 'y\n' | reged -I /mnt/fw/Windows/System32/config/SYSTEM 'HKEY_LOCAL_MACHINE\SYSTEM' /tmp/lab.reg 2>&1 | tail -2

echo "===== 7) 卸载 + 压缩 ====="
sync; umount /mnt/fe; umount /mnt/fw; losetup -d "$LOOP"; trap - EXIT
rm -f "$OUT"
qemu-img convert -f raw -O qcow2 -c "$IMG" "$OUT"
qemu-img check "$OUT" 2>&1 | tail -2
echo "  raw=$(du -h "$IMG"|cut -f1)  qcow2=$(du -h "$OUT"|cut -f1)"