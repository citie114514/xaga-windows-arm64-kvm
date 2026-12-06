#!/system/bin/sh
# ============================================================================
#  run-venus-server.sh —— 在 Android 上启动 venus render server
#
#  用法（设备上，需 root）:
#      su -c 'sh /data/local/tmp/run-venus-server.sh [start|stop|status|test]'
#
#  前置:
#      /data/local/tmp/venus/      virgl_test_server + virgl_render_server
#                                  + libvirglrenderer.so + libepoxy.so
#      /data/local/tmp/gpu/panvk.json   PanVK ICD
#
#  这个 server 是路线 B（KVM ARM64）的宿主侧组件：guest 的 Vulkan 调用经
#  vtest socket 送到这里，由它 dlopen PanVK 在真 GPU 上执行。
# ============================================================================

VENUS=/data/local/tmp/venus
SOCK=/data/local/tmp/venus.sock
LOG=/data/local/tmp/venus-server.log
PIDF=/data/local/tmp/venus-server.pid
ICD=/data/local/tmp/gpu/panvk.json

start() {
    if [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; then
        echo "已在运行 (pid $(cat "$PIDF"))"
        return 0
    fi
    rm -f "$SOCK"
    cd "$VENUS" || exit 1
    export VK_ICD_FILENAMES="$ICD"
    export LD_LIBRARY_PATH="$VENUS"
    export VN_DEBUG=${VN_DEBUG:-vtest}
    export VN_PERF=${VN_PERF:-no_fence_feedback}
    nohup ./virgl_test_server --venus --no-virgl --socket-path="$SOCK" \
        > "$LOG" 2>&1 &
    echo $! > "$PIDF"
    sleep 3
    if kill -0 "$(cat "$PIDF")" 2>/dev/null; then
        echo "✅ 已启动 (pid $(cat "$PIDF"))"
        echo "   socket: $SOCK"
        [ -S "$SOCK" ] && echo "   socket 已创建 ✅" || echo "   ⚠️ socket 未创建"
    else
        echo "❌ 启动失败"
        cat "$LOG"
        return 1
    fi
}

stop() {
    if [ -f "$PIDF" ]; then
        PID=$(cat "$PIDF")
        kill "$PID" 2>/dev/null
        sleep 1
        kill -9 "$PID" 2>/dev/null
        rm -f "$PIDF"
        echo "已停止"
    else
        pkill -f virgl_test_server 2>/dev/null
        pkill -f virgl_render_server 2>/dev/null
        echo "已清理"
    fi
    rm -f "$SOCK"
}

status() {
    echo "=== 进程 ==="
    ps -A 2>/dev/null | grep -E 'virgl_(test|render)_server' | grep -v grep || echo "  无"
    echo "=== socket ==="
    ls -la "$SOCK" 2>/dev/null || echo "  无"
    echo "=== 日志（尾 30 行）==="
    tail -30 "$LOG" 2>/dev/null || echo "  无"
}

case "${1:-status}" in
    start)  start ;;
    stop)   stop ;;
    status) status ;;
    restart) stop; sleep 1; start ;;
    *)      echo "用法: $0 [start|stop|status|restart]"; exit 1 ;;
esac
