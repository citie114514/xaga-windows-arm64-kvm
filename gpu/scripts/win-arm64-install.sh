#!/usr/bin/env bash
# win-arm64-install.sh —— 把 Windows 11 ARM64 装到 xaga 上（PC 侧运行，需 adb）
#
# 前提：
#   - 手机已连 adb（无线调试）
#   - 本机有 ISO：26100.1_PROFESSIONAL_ARM64_EN-US.ISO（4.27 GB）
#   - 手机 /data 有 ≥ 30 GB 空闲
#
# 用法：
#   ./win-arm64-install.sh -s <serial> --iso /path/to.iso [--disk-gb 64] [--mem 4096]
#   ./win-arm64-install.sh -s <serial> --iso ... --boot-only   # 已装好，只启动
#
# 设计：镜像、驱动、vars 全放 /data/local/tmp/xaga-vm/win/，卸载删这一个目录。
set -euo pipefail

ADB="${ADB:-adb}"
SERIAL=""
ISO=""
DISK_GB=64
MEM=4096
BOOT_ONLY=0
DEST=/data/local/tmp/xaga-vm/win
QEMU_REMOTE=/data/local/tmp/xaga-vm/qemu/qemu-system-aarch64

while [ $# -gt 0 ]; do
    case "$1" in
        -s|--serial) SERIAL="$2"; shift 2 ;;
        --iso) ISO="$2"; shift 2 ;;
        --disk-gb) DISK_GB="$2"; shift 2 ;;
        --mem) MEM="$2"; shift 2 ;;
        --boot-only) BOOT_ONLY=1; shift ;;
        -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
        *) echo "unknown arg: $1"; exit 1 ;;
    esac
done

say() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

[ -n "$SERIAL" ] || die "必须用 -s 指定设备序列号"
"$ADB" -s "$SERIAL" get-state >/dev/null 2>&1 || die "设备 $SERIAL 不可用"

sh_dev() { "$ADB" -s "$SERIAL" shell "su -c '$*'"; }

# ---------- 检查 ----------
say "检查设备"
FREE_KB=$(sh_dev "df -k /data | awk 'NR==2{print \$4}'" | tr -d '\r ')
FREE_GB=$(( ${FREE_KB:-0} / 1024 / 1024 ))
echo "  /data 可用: ${FREE_GB} GB"
[ "$FREE_GB" -ge $(( DISK_GB + 12 )) ] || die "空间不足：需要 $(( DISK_GB + 12 )) GB（磁盘 ${DISK_GB}G + ISO/系统开销），当前 ${FREE_GB} GB"

sh_dev "ls $QEMU_REMOTE" >/dev/null 2>&1 || die "找不到 QEMU：$QEMU_REMOTE（先跑 scripts/install.sh --with-qemu）"

mkdir -p "$DEST" 2>/dev/null || true
sh_dev "mkdir -p $DEST"

# ---------- 推 ISO ----------
if [ "$BOOT_ONLY" -eq 0 ]; then
    [ -n "$ISO" ] || die "首次安装需要 --iso 指定 ISO 路径"
    [ -f "$ISO" ] || die "ISO 不存在: $ISO"
    say "推送 ISO（$(du -h "$ISO" | cut -f1)）"
    "$ADB" -s "$SERIAL" push "$ISO" "$DEST/win11.iso"
else
    say "跳过 ISO（--boot-only）"
fi

# ---------- 建磁盘 ----------
if [ "$BOOT_ONLY" -eq 0 ]; then
    say "创建 ${DISK_GB}G 磁盘（稀疏）"
    sh_dev "rm -f $DEST/win11.raw; truncate -s ${DISK_GB}G $DEST/win11.raw 2>/dev/null || dd if=/dev/zero of=$DEST/win11.raw bs=1M count=1 seek=\$(( ${DISK_GB}*1024-1 )) 2>/dev/null"
    sh_dev "ls -la $DEST/win11.raw"
fi

# ---------- 启动 ----------
say "启动 QEMU"
# Windows ARM64 关键点：highmem=off；首次装要挂 CDROM 并从它启动
BOOT_ARGS=""
if [ "$BOOT_ONLY" -eq 0 ]; then
    BOOT_ARGS="-drive if=none,file=$DEST/win11.iso,format=raw,media=cdrom,readonly=on,id=cd0 -device virtio-blk-pci,drive=cd0,romfile= -boot order=d"
fi

sh_dev "for p in \$(pidof qemu-system-aarch64); do kill -9 \$p 2>/dev/null; done; sleep 2"

sh_dev "cd \$(dirname $QEMU_REMOTE) && \
  LD_LIBRARY_PATH=\$(dirname $QEMU_REMOTE) setsid $QEMU_REMOTE \
  -name win11-arm64 \
  -machine virt,highmem=off \
  -accel kvm -cpu host \
  -smp 4 -m $MEM \
  -drive if=pflash,format=raw,readonly=on,file=\$(dirname $QEMU_REMOTE)/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$DEST/vars-win.fd \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=512M,romfile= \
  -display none -vnc :0,password=off \
  -device qemu-xhci -device usb-kbd -device usb-tablet \
  -drive if=none,file=$DEST/win11.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  $BOOT_ARGS \
  -netdev user,id=n0,hostfwd=tcp::3389-:3389,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$DEST/serial.log \
  -monitor tcp:127.0.0.1:4444,server=on,wait=off \
  </dev/null >$DEST/qemu.err 2>&1 &"

sleep 6
echo
say "已启动"
"$ADB" -s "$SERIAL" forward tcp:5900 tcp:5900 >/dev/null 2>&1 || true
echo "  VNC  : 连 127.0.0.1:5900（adb forward 已建）"
echo "  串口 : $DEST/serial.log"
echo "  错误 : $DEST/qemu.err"
echo
echo "首次安装要点："
echo "  - Windows Setup 首屏按 Shift+F10 开 cmd，跑："
echo "      reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1"
echo "      reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1"
echo "      reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1"
echo "    然后关掉 cmd 继续装（QEMU virt 没有 TPM 2.0）"
echo "  - 装完把 viogpu3d 驱动包拷进 guest，管理员 cmd 里："
echo "      bcdedit /set testsigning on   （重启）"
echo "      certutil -addstore Root VirtIOTestCert.cer"
echo "      certutil -addstore TrustedPublisher VirtIOTestCert.cer"
echo "      pnputil /add-driver viogpu3d.inf /install"
echo "  - 之后用 --boot-only 启动（不挂 ISO）"
