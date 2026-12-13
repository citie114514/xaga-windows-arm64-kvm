#!/bin/bash
# inject-drivers.sh —— 离线给 Win11 ARM64 raw 注入 virtio 驱动 + unattend
#
# 设计要点：
#   1. 工作对象是 WSL 内的 win11arm64.raw（工作副本）
#   2. 回滚锚点是 C:\xaga-win\win11x.qcow2（已验证能进内核），本脚本不动它
#   3. 驱动来源：
#      - virtio-win-0.1.302 ISO 的 w11/ARM64/*（12 个驱动，含 viostor/vioscsi/NetKVM/Balloon/viofs）
#      - viogpu3d v0.6（utmapp/viogpu-wddm）→ 覆盖显示+3D+Venus ICD
#   4. unattend 放 C:\Windows\Panther\unattend.xml
set -euo pipefail

W=/home/citie/winbuild/w11work
IMG=$W/win11arm64.raw
VISO='/mnt/d/Administrator/下载/virtio-win（应该是新版）.iso'
G3D=/mnt/c/xaga-win/viogpu-wddm/v0.6/viogpu3d-arm64x-signed.zip
UNATT=/mnt/c/Users/Administrator/Documents/deepseek-harness/default-workspace/unattend-win11.xml

[ -f "$IMG" ] || { echo "缺 raw"; exit 1; }

echo "===== 1) 提取 virtio-win w11/ARM64 ====="
rm -rf /tmp/vd && mkdir -p /tmp/vd
7z x -y "$VISO" -o/tmp/vd "*w11/ARM64/*" >/dev/null 2>&1
echo "  INF 数: $(find /tmp/vd -name '*.inf' | wc -l)"

echo "===== 2) 提取 viogpu3d v0.6 ====="
rm -rf /tmp/v3d && mkdir -p /tmp/v3d
cd /tmp/v3d && unzip -q "$G3D" 2>/dev/null || 7z x -y "$G3D" -o/tmp/v3d >/dev/null 2>&1
find /tmp/v3d -name "viogpu3d.sys" -o -name "viogpu3d.inf" | head -4

echo "===== 3) 挂载 raw ====="
LOOP=$(losetup -f --show -P "$IMG"); echo "  loop=$LOOP"
cleanup() { umount /mnt/wd 2>/dev/null||true; umount /mnt/we 2>/dev/null||true; losetup -d "$LOOP" 2>/dev/null||true; }
trap cleanup EXIT
mkdir -p /mnt/wd /mnt/we
mount "${LOOP}p3" /mnt/wd
mount "${LOOP}p1" /mnt/we

echo "===== 4) 拷驱动到 C:\\Drivers ====="
rm -rf /mnt/wd/Drivers; mkdir -p /mnt/wd/Drivers
n=0
for d in /tmp/vd/*/w11/ARM64; do
  [ -d "$d" ] || continue
  name=$(basename "$(dirname "$(dirname "$d")")")
  mkdir -p "/mnt/wd/Drivers/$name"
  cp -f "$d"/* "/mnt/wd/Drivers/$name/" 2>/dev/null || true
  n=$((n+1))
done
echo "  virtio-win 驱动目录: $n"

# viogpu3d：3D + Venus ICD，覆盖显示
SRC3D=$(dirname "$(find /tmp/v3d -name viogpu3d.inf | head -1)")
if [ -n "$SRC3D" ] && [ -d "$SRC3D" ]; then
  mkdir -p /mnt/wd/Drivers/viogpu3d
  cp -f "$SRC3D"/* /mnt/wd/Drivers/viogpu3d/
  echo "  viogpu3d 已拷入（$(ls "$SRC3D" | wc -l) 个文件）"
else
  echo "  [警告] viogpu3d 未找到"
fi

echo "  驱动文件总数: $(find /mnt/wd/Drivers -type f | wc -l)"
echo "  INF 总数: $(find /mnt/wd/Drivers -name '*.inf' | wc -l)"
ls /mnt/wd/Drivers

echo "===== 5) 写 unattend ====="
mkdir -p /mnt/wd/Windows/Panther
cp "$UNATT" /mnt/wd/Windows/Panther/unattend.xml
ls -la /mnt/wd/Windows/Panther/unattend.xml

echo "===== 6) 复核 BCD 改造仍在 ====="
hivexsh /mnt/we/efi/microsoft/boot/bcd <<'EOS' 2>&1 | head -2
cd \Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}\Elements\12000002
lsval
EOS

echo "===== 7) 卸载 ====="
sync; umount /mnt/we; umount /mnt/wd; losetup -d "$LOOP"; trap - EXIT
echo "  完成"
df -h / | tail -1