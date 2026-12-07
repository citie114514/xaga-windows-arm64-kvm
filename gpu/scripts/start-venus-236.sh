#!/system/bin/sh
# .236 上启动 venus server（有 KVM 那台）
SOCK=/data/local/tmp/venus.sock
pkill -9 -f virgl_test_server 2>/dev/null
pkill -9 -f virgl_render_server 2>/dev/null
sleep 1
rm -f "$SOCK"
cd /data/local/tmp/venus || exit 1
export VK_ICD_FILENAMES=/data/local/tmp/gpu/panvk.json
export LD_LIBRARY_PATH=/data/local/tmp/venus
export VN_DEBUG=vtest
export VN_PERF=no_fence_feedback
setsid ./virgl_test_server --venus --no-virgl --socket-path="$SOCK" \
    </dev/null >/data/local/tmp/vs.log 2>&1 &
sleep 3
echo "--- 进程 ---"
ps -A | grep virgl | grep -v grep
echo "--- socket ---"
ls -la "$SOCK" 2>&1
echo "--- 日志 ---"
cat /data/local/tmp/vs.log 2>/dev/null | head -10
