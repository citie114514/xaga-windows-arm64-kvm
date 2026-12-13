#!/bin/bash
# fix-esp.sh —— 给 Dism++ 释放出来的 VHDX/qcow2 补 UEFI 引导
#
# 背景：Dism++ 释放镜像后 ESP 分区是空的（只有 System Volume Information），
# UEFI 报 `BdsDxe: failed to load Boot0001 "UEFI QEMU NVMe Ctrl nvme 1" ...: Not Found`。
#
# 本脚本做：
#   1. 从 Windows 分区取 bootmgfw.efi，放到 ESP 的两个默认路径
#   2. 从模板拷 BCD，并把 device/osdevice 改成本盘的 GPT partition 元素
#   3. 补字体与 boot.stl（BCD 显示中文/进度条需要）
#
# 用法： bash fix-esp.sh <qcow2路径> <bcd模板目录>
#   例： bash fix-esp.sh /mnt/c/xaga-win/win11v.qcow2 /home/citie/winbuild/w11fresh/efi
set -euo pipefail

IMG="${1:?用法: bash fix-esp.sh <qcow2> <bcd模板efi目录>}"
TPL="${2:-/home/citie/winbuild/w11fresh/efi}"
WS=/mnt/c/Users/Administrator/Documents/deepseek-harness/default-workspace

[ -f "$IMG" ] || { echo "找不到 $IMG"; exit 1; }
[ -f "$TPL/microsoft/boot/bcd" ] || { echo "模板里没有 bcd: $TPL/microsoft/boot/bcd"; exit 1; }

echo "===== 1) 挂 nbd ====="
modprobe nbd max_part=16 2>/dev/null || true
qemu-nbd -d /dev/nbd0 2>/dev/null || true
qemu-nbd -c /dev/nbd0 "$IMG"
sleep 3
partprobe /dev/nbd0 2>/dev/null || true
sleep 2

DISK_GUID=$(sgdisk -p /dev/nbd0 2>/dev/null | awk '/Disk identifier \(GUID\)/{print $4}')
PART3_GUID=$(sgdisk -i 3 /dev/nbd0 2>/dev/null | awk '/Partition unique GUID/{print $4}')
echo "  disk=$DISK_GUID"
echo "  p3  =$PART3_GUID"
[ -n "$DISK_GUID" ] && [ -n "$PART3_GUID" ] || { echo "读不到 GPT GUID"; qemu-nbd -d /dev/nbd0; exit 1; }

echo "===== 2) 挂 ESP(p2) 与 Windows(p3) ====="
mkdir -p /mnt/fesp /mnt/fwin
for i in 1 2 3; do mount /dev/nbd0p2 /mnt/fesp 2>/dev/null && break; partprobe /dev/nbd0 2>/dev/null; sleep 2; done
mount /dev/nbd0p3 /mnt/fwin
mountpoint -q /mnt/fesp || { echo "ESP 挂不上"; qemu-nbd -d /dev/nbd0; exit 1; }

echo "===== 3) 拷 bootmgfw.efi 到 ESP ====="
BMGFW=/mnt/fwin/Windows/Boot/EFI/bootmgfw.efi
[ -f "$BMGFW" ] || { echo "Windows 分区里没有 $BMGFW"; }
mkdir -p /mnt/fesp/efi/boot /mnt/fesp/efi/microsoft/boot
if [ -f "$BMGFW" ]; then
  cp "$BMGFW" /mnt/fesp/efi/boot/bootaa64.efi
  cp "$BMGFW" /mnt/fesp/efi/microsoft/boot/bootmgfw.efi
  echo "  bootmgfw=$(stat -c%s "$BMGFW") B"
fi

echo "===== 4) 写 BCD ====="
cp "$TPL/microsoft/boot/bcd" /mnt/fesp/efi/microsoft/boot/bcd
cp -r "$TPL/microsoft/boot/fonts" /mnt/fesp/efi/microsoft/boot/ 2>/dev/null || true
cp "$TPL/microsoft/boot/boot.stl" /mnt/fesp/efi/microsoft/boot/ 2>/dev/null || true

python3 "$WS/bcd-fix.py" "$DISK_GUID" "$PART3_GUID" /mnt/fesp/efi/microsoft/boot/bcd 2>&1 | tail -6

echo "===== 5) 回读验证 ====="
hivexsh /mnt/fesp/efi/microsoft/boot/bcd <<'EOS' 2>&1 | head -2
cd \Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}\Elements\12000002
lsval
EOS
echo "  --- ESP 最终内容 ---"
find /mnt/fesp/efi -type f 2>/dev/null | head -10
echo "  ESP 文件数: $(find /mnt/fesp -type f 2>/dev/null | wc -l)"

echo "===== 6) 收尾 ====="
sync
umount /mnt/fesp; umount /mnt/fwin
qemu-nbd -d /dev/nbd0 2>/dev/null
echo "  完成"