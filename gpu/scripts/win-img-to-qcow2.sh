#!/bin/bash
# win-img-to-qcow2.sh <输入镜像> <输出qcow2>
# 保持分区布局（GPT 原样），压缩成 qcow2；转换前后打印分区表做对照
set -euo pipefail
IN="${1:?用法: win-img-to-qcow2.sh <输入镜像> <输出qcow2>}"
OUT="${2:?用法: win-img-to-qcow2.sh <输入镜像> <输出qcow2>}"
[ -f "$IN" ] || { echo "找不到 $IN"; exit 1; }
echo "===== 输入 ====="
qemu-img info "$IN" | sed -n '1,8p'
ls -l "$IN" | awk '{print "size:", $5}'
echo "===== 原分区表（sgdisk）====="
sgdisk -p "$IN" 2>/dev/null | sed -n '1,20p' || echo "(sgdisk 读不了，跳过)"
echo "===== 转 qcow2（-c 压缩，保持布局）====="
rm -f "$OUT"
qemu-img convert -p -O qcow2 -c "$IN" "$OUT"
qemu-img check "$OUT" 2>&1 | tail -2
ls -l "$OUT" | awk '{print "out size:", $5}'
echo "===== 输出分区表 ====="
sgdisk -p "$OUT" 2>/dev/null | sed -n '1,20p' || true
echo "===== 输出文件头 ====="
xxd -l 16 "$OUT" | head -2
