#!/system/bin/sh
# 宿主侧 venus 栈：vtest 服务端 + TCP 中继（需要 root，因为 unix socket 建在 /data/local/tmp 被 SELinux 限制）
D=/data/local/tmp/venus2
PORT="${1:-5555}"

for p in $(pidof virgl_test_server) $(pidof virgl_render_server) $(pidof vtcpbridge); do kill -9 "$p" 2>/dev/null; done
sleep 1
rm -f "$D/vtest.sock" "$D/server.log" "$D/start.out" "$D/bridge.out"

cd "$D" || exit 1
export LD_LIBRARY_PATH="$D"
export VIRGL_LOG_LEVEL=debug
export VIRGL_LOG_FILE="$D/server.log"
# venus 的 proxy 默认 fork /libexec/virgl_render_server，指到我们自己的二进制
export RENDER_SERVER_EXEC_PATH="$D/virgl_render_server"

setsid ./virgl_test_server --venus --no-virgl --socket-path="$D/vtest.sock" > start.out 2>&1 &
sleep 2
setsid ./vtcpbridge "$PORT" "$D/vtest.sock" > bridge.out 2>&1 &
sleep 1

echo "--- procs ---"
ps -A 2>/dev/null | grep -E "virgl|vtcpbridge" | grep -v grep
echo "--- sock ---"
ls -la "$D/vtest.sock" 2>&1
echo "--- start.out ---"
cat start.out 2>/dev/null
echo "--- bridge.out ---"
cat bridge.out 2>/dev/null
