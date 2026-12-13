#!/bin/bash
# fix-esp-vhdx.sh —— 给 VHDX 补 UEFI 引导（不转 qcow2，原地修改）
# 用法: bash fix-esp-vhdx.sh <vhdx路径> [bcd模板efi目录]
set -euo pipefail

IMG="${1:?用法: bash fix-esp-vhdx.sh <vhdx> [模板efi目录]}"
TPL="${2:-/home/citie/winbuild/w11fresh/efi}"
WS=/mnt/c/Users/Administrator/Documents/deepseek-harness/default-workspace

[ -f "$IMG" ] || { echo "找不到 $IMG"; exit 1; }
[ -f "$TPL/microsoft/boot/bcd" ] || { echo "模板缺 bcd: $TPL/microsoft/boot/bcd"; exit 1; }

echo "===== 1) 挂 nbd (vhdx) ====="
modprobe nbd max_part=16 2>/dev/null || true
qemu-nbd -d /dev/nbd0 2>/dev/null || true
qemu-nbd -f vhdx -c /dev/nbd0 "$IMG"
sleep 3
partprobe /dev/nbd0 2>/dev/null || true
sleep 2

DISK_GUID=$(sgdisk -p /dev/nbd0 2>/dev/null | awk '/Disk identifier \(GUID\)/{print $4}')
PART3_GUID=$(sgdisk -i 3 /dev/nbd0 2>/dev/null | awk '/Partition unique GUID/{print $4}')
echo "  disk=$DISK_GUID"
echo "  p3  =$PART3_GUID"
[ -n "$DISK_GUID" ] && [ -n "$PART3_GUID" ] || { echo "读不到 GPT GUID"; qemu-nbd -d /dev/nbd0; exit 1; }

echo "===== 2) 挂 ESP(p2) ====="
mkdir -p /mnt/fesp
for i in 1 2 3 4; do
  mount /dev/nbd0p2 /mnt/fesp 2>/dev/null && break
  partprobe /dev/nbd0 2>/dev/null; sleep 2
done
mountpoint -q /mnt/fesp || { echo "ESP 挂不上"; qemu-nbd -d /dev/nbd0; exit 1; }

echo "===== 3) 写引导文件 ====="
mkdir -p /mnt/fesp/efi/boot /mnt/fesp/efi/microsoft/boot
cp "$TPL/boot/bootaa64.efi" /mnt/fesp/efi/boot/bootaa64.efi
cp "$TPL/boot/bootaa64.efi" /mnt/fesp/efi/microsoft/boot/bootmgfw.efi
cp "$TPL/microsoft/boot/bcd" /mnt/fesp/efi/microsoft/boot/bcd
cp -r "$TPL/microsoft/boot/fonts" /mnt/fesp/efi/microsoft/boot/ 2>/dev/null || true
cp "$TPL/microsoft/boot/boot.stl" /mnt/fesp/efi/microsoft/boot/ 2>/dev/null || true
echo "  bootaa64.efi=$(stat -c%s "$TPL/boot/bootaa64.efi") B"

echo "===== 4) 改造 BCD (Setup -> partition) ====="
python3 "$WS/bcd-fix.py" "$DISK_GUID" "$PART3_GUID" /mnt/fesp/efi/microsoft/boot/bcd 2>&1 | tail -6

echo "===== 5) 回读 ====="
hivexsh /mnt/fesp/efi/microsoft/boot/bcd <<'EOS' 2>&1 | head -2
cd \Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}\Elements\12000002
lsval
EOS
echo "  ESP 文件数: $(find /mnt/fesp -type f 2>/dev/null | wc -l)"
find /mnt/fesp/efi -type f 2>/dev/null | head -8

echo "===== 6) 收尾 ====="
sync
umount /mnt/fesp
qemu-nbd -d /dev/nbd0 2>/dev/null
echo "  完成"