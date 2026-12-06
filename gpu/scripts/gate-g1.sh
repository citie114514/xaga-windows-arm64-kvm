#!/system/bin/sh
# ============================================================================
#  gate-g1.sh —— G1 闸门一键判定（PanVK 能否在设备上跑）
#
#  用法（设备上，需 root）:
#      su -c 'sh gate-g1.sh'
#
#  前置: PanProbe 已安装（dev.zenithblue.panvktest），或允许本脚本提示安装。
#
#  判据（全部通过才算 G1 通过）:
#      1) kbase 走 CSF 驱动（不是 JM fallback）
#      2) queue_group_create layout == 32（40/112 表示 fallback）
#      3) tiler_heap_init layout == 16
#      4) panvk 识别出 arch v10 / Mali-G610
#      5) PanProbe 结果 pass >= 41 且 fail == 0
#
#  输出: /data/local/tmp/gate-g1.json + 屏幕摘要
# ============================================================================

OUT=/data/local/tmp/gate-g1.json
LOG=/data/local/tmp/gate-g1.log
PKG=dev.zenithblue.panvktest

echo "============================================================"
echo " G1 闸门: PanVK on xaga"
echo "============================================================"

# ---------- 0. 前置 ----------
if ! pm list packages 2>/dev/null | grep -q "$PKG"; then
    echo "❌ PanProbe 未安装（$PKG）"
    echo "   在 PC 上: adb install -r PanProbe-v1.3.2.apk"
    echo "   下载: https://github.com/zenithblue-oss/panprobe/releases/tag/panprobe-v1.3.2"
    exit 1
fi

# ---------- 1. 清空并启动 ----------
am force-stop "$PKG" 2>/dev/null
logcat -c 2>/dev/null
sleep 1

echo "[1] 启动 PanProbe autorun（41 项，约 2-4 分钟）"
am start -n "$PKG/.MainActivity" --es autorun all >/dev/null 2>&1

# ---------- 2. 轮询结果 ----------
echo "[2] 等待结果"
FOUND=no
i=0
while [ $i -lt 60 ]; do
    sleep 5
    i=$((i+1))
    # 只读最近 800 行，避免全量 logcat 卡死
    logcat -d -t 800 -s PanProbe:* 2>/dev/null > "$LOG"
    if grep -q 'PANPROBE_RESULT' "$LOG" 2>/dev/null; then
        FOUND=yes
        break
    fi
    printf '.'
done
echo

if [ "$FOUND" != yes ]; then
    echo "❌ 超时（300s）未见 PANPROBE_RESULT"
    echo "   可能原因: 应用被杀 / 屏幕锁定 / 驱动加载失败"
    echo "   手动跑: 打开 PanProbe → Run all"
    logcat -d -t 400 -s MESA:* PanProbe:* 2>/dev/null | tail -20
    exit 2
fi

RESULT=$(grep 'PANPROBE_RESULT' "$LOG" | tail -1)
echo "[3] $RESULT"

# ---------- 3. 抽取驱动日志 ----------
logcat -d -t 800 -s MESA:* 2>/dev/null >> "$LOG"

CSF=$(grep -c 'kbase: CSF driver' "$LOG" 2>/dev/null)
UAPI=$(grep -o 'uAPI version [0-9.]*' "$LOG" 2>/dev/null | head -1 | sed 's/uAPI version //')
QG_LAYOUT=$(grep -o 'queue_group_create layout=[0-9]*' "$LOG" 2>/dev/null | head -1 | grep -o '[0-9]*$')
TH_LAYOUT=$(grep -o 'tiler_heap_init layout=[0-9]*' "$LOG" 2>/dev/null | head -1 | grep -o '[0-9]*$')
ARCH=$(grep -o 'arch v[0-9]*' "$LOG" 2>/dev/null | head -1 | sed 's/arch //')
MODEL=$(grep -o 'model Mali-[A-Za-z0-9]*' "$LOG" 2>/dev/null | head -1 | sed 's/model //')
DRIVER=$(echo "$RESULT" | grep -o 'driver=[^ ]*.*p[0-9]*)' | sed 's/driver=//')
PASS=$(echo "$RESULT" | grep -o 'pass=[0-9]*' | grep -o '[0-9]*')
FAIL=$(echo "$RESULT" | grep -o 'fail=[0-9]*' | grep -o '[0-9]*')

# ---------- 4. 逐条判定 ----------
echo
echo "============================================================"
echo " 判据"
echo "============================================================"

V1=FAILED; V2=FAILED; V3=FAILED; V4=FAILED; V5=FAILED

[ "${CSF:-0}" -gt 0 ] && { V1=PASS; echo "  [1] CSF 驱动           ✅ ($UAPI)"; } \
                       || echo "  [1] CSF 驱动           ❌ 走了 JM fallback"

[ "${QG_LAYOUT:-0}" = "32" ] && { V2=PASS; echo "  [2] queue_group layout ✅ (32)"; } \
    || echo "  [2] queue_group layout ❌ (${QG_LAYOUT:-?}，32 才对；40/112 是 fallback)"

[ "${TH_LAYOUT:-0}" = "16" ] && { V3=PASS; echo "  [3] tiler_heap layout  ✅ (16)"; } \
    || echo "  [3] tiler_heap layout  ❌ (${TH_LAYOUT:-?}，16 才对)"

if [ "$ARCH" = "v10" ] && echo "$MODEL" | grep -q 'G610'; then
    V4=PASS; echo "  [4] GPU 识别           ✅ ($ARCH / $MODEL)"
else
    echo "  [4] GPU 识别           ❌ (${ARCH:-?} / ${MODEL:-?})"
fi

if [ "${PASS:-0}" -ge 41 ] && [ "${FAIL:-1}" = "0" ]; then
    V5=PASS; echo "  [5] PanProbe           ✅ pass=$PASS fail=$FAIL"
else
    echo "  [5] PanProbe           ❌ pass=${PASS:-0} fail=${FAIL:-?}"
fi

# ---------- 5. 总结 ----------
ALL=PASS
for v in $V1 $V2 $V3 $V4 $V5; do
    [ "$v" != PASS ] && ALL=FAILED
done

echo
if [ "$ALL" = PASS ]; then
    echo " 🎉 G1 通过 —— PanVK 可用，两条路线的宿主 renderer 就绪"
else
    echo " ⚠️  G1 未通过 —— 见上面标 ❌ 的项"
fi

# ---------- 6. JSON ----------
cat > "$OUT" <<EOF
{
  "gate": "G1",
  "device": "$(getprop ro.product.device)",
  "kernel": "$(uname -r)",
  "csf": "$([ "${CSF:-0}" -gt 0 ] && echo yes || echo no)",
  "uapi": "${UAPI:-}",
  "queue_group_layout": "${QG_LAYOUT:-}",
  "tiler_heap_layout": "${TH_LAYOUT:-}",
  "arch": "${ARCH:-}",
  "model": "${MODEL:-}",
  "driver": "$DRIVER",
  "pass": "${PASS:-0}",
  "fail": "${FAIL:-}",
  "verdict": "$([ "$ALL" = PASS ] && echo panvk_ready || echo panvk_not_ready)"
}
EOF

echo
echo "报告: $OUT"
cat "$OUT"
