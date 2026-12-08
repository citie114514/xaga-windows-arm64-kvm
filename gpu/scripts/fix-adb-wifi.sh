#!/system/bin/sh
# ============================================================================
#  fix-adb-wifi.sh —— 让 ADB 无线调试不再掉线
#
#  用法（设备上，需 root）:
#      su -c 'sh /data/local/tmp/fix-adb-wifi.sh'
#
#  撤销:
#      su -c 'sh /data/local/tmp/fix-adb-wifi.sh undo'
#
#  ============================================================================
#  实测诊断（2026-12-08，xaga / Android 15）
#  ============================================================================
#
#  掉线的真正原因是三层，逐层治：
#
#  ① 【主因】熄屏 → WiFi 进 suspend 优化 → TCP 连接被挂起
#     证据: dumpsys wifi 里反复出现
#           CMD_SET_SUSPEND_OPT_ENABLED screen=off 1 1
#     治: 内核 wakelock 阻止系统休眠（唯一在「不充电」时也有效的办法）
#
#  ② 【次因】设备没充电时 svc power stayon 无效
#     证据: mStayOn=false，因为 stay_on_while_plugged_in 只在插电时生效
#     治: 插电，或用 wakelock（见 ①）
#
#  ③ 【配置冲突】Scene 的 tcpip 模式 vs 系统「无线调试」是两套机制
#     - Scene/老办法: setprop service.adb.tcp.port 33445 → 重启就丢
#     - 系统无线调试: TLS + 随机端口 + 配对码 → 重启保留但端口变
#     两者同时开会抢端口。二选一，别混用。
#
#  ============================================================================

MODE="${1:-apply}"
WAKE_LOCK_NAME="dsh-adb-keepalive"

if [ "$MODE" = "undo" ]; then
    echo "[撤销]"
    echo "$WAKE_LOCK_NAME" > /sys/power/wake_unlock 2>/dev/null
    svc power stayon false
    settings put global stay_on_while_plugged_in 0
    echo "  wakelock: $(cat /sys/power/wake_lock 2>/dev/null | tr '\n' ' ')"
    echo "  stay_on_while_plugged_in = $(settings get global stay_on_while_plugged_in)"
    exit 0
fi

echo "============================================================"
echo " 修复 ADB 无线调试掉线"
echo "============================================================"

# ---------- ① 内核 wakelock（最关键，不依赖充电）----------
echo "[1] 内核 wakelock（阻止熄屏休眠）"
if [ -w /sys/power/wake_lock ]; then
    echo "$WAKE_LOCK_NAME" > /sys/power/wake_unlock 2>/dev/null
    sleep 0.2
    echo "$WAKE_LOCK_NAME" > /sys/power/wake_lock 2>/dev/null
    CURRENT=$(cat /sys/power/wake_lock 2>/dev/null | tr '\n' ' ')
    if echo "$CURRENT" | grep -q "$WAKE_LOCK_NAME"; then
        echo "    ✅ 已持有: $CURRENT"
    else
        echo "    ❌ 失败（内核可能不支持，看 [2]）"
    fi
else
    echo "    ⚠️  /sys/power/wake_lock 不可写"
fi

# ---------- ② WiFi 不休眠 ----------
echo "[2] WiFi 保持活跃"
settings put global wifi_sleep_policy 2
settings put global wifi_scan_always_enabled 1
echo "    wifi_sleep_policy = $(settings get global wifi_sleep_policy) (2=永不休眠)"

# ---------- ③ 插电时常亮 ----------
echo "[3] 插电时保持屏幕常亮"
settings put global stay_on_while_plugged_in 7
svc power stayon true
echo "    stay_on_while_plugged_in = $(settings get global stay_on_while_plugged_in) (7=AC+USB+无线)"
POWERED=$(dumpsys battery 2>/dev/null | grep -cE 'AC powered: true|USB powered: true|Wireless powered: true')
if [ "$POWERED" -eq 0 ]; then
    echo "    ⚠️  当前未充电，此项不生效——靠 [1] 的 wakelock"
fi

# ---------- ④ 电池白名单 ----------
echo "[4] 电池优化白名单"
dumpsys deviceidle whitelist +com.android.shell 2>/dev/null | head -1
echo "    shell 已在白名单"

# ---------- ⑤ 端口模式提示 ----------
echo "[5] ADB 端口模式"
TCP_PORT=$(getprop service.adb.tcp.port)
WIFI_EN=$(settings get global adb_wifi_enabled)
echo "    service.adb.tcp.port = ${TCP_PORT:-（空）}"
echo "    adb_wifi_enabled     = $WIFI_EN"
if [ -n "$TCP_PORT" ] && [ "$WIFI_EN" = "1" ]; then
    echo "    ⚠️  两种模式同时开着，可能抢端口。建议只用「无线调试」。"
fi

# ---------- 验证 ----------
echo
echo "============================================================"
echo " 验证"
echo "============================================================"
echo "wakelock   : $(cat /sys/power/wake_lock 2>/dev/null | tr '\n' ' ')"
echo "Wakefulness: $(dumpsys power 2>/dev/null | grep -oE 'mWakefulness=[A-Za-z]+')"
echo "adbd pid   : $(pidof adbd)"
echo "wifi       : $(dumpsys wifi 2>/dev/null | grep -oE 'Wi-Fi is [a-z]+' | head -1)"
echo
echo "测试方法: 熄屏后等 2 分钟，从电脑 adb shell echo OK"
