#!/system/bin/sh
# 启动 venus vtest 服务端（dma_heap 分配版）
D=/data/local/tmp/venus2
cd "$D" || exit 1
for p in $(pidof virgl_test_server) $(pidof virgl_render_server); do kill -9 "$p" 2>/dev/null; done
sleep 1
rm -f vtest.sock server.log start.out
export LD_LIBRARY_PATH="$D"
export VIRGL_LOG_LEVEL=debug
export VIRGL_LOG_FILE="$D/server.log"
./virgl_test_server --venus --no-virgl --socket-path="$D/vtest.sock" > start.out 2>&1 &
echo "pid=$!"
