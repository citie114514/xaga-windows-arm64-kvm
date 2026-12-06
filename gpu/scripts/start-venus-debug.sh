#!/system/bin/sh
R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
pkill -9 -f virgl_test_server 2>/dev/null
pkill -9 -f virgl_render_server 2>/dev/null
sleep 1
rm -f "$R/tmp/venus/vtest.sock"
cd /data/local/tmp/venus || exit 1
export VK_ICD_FILENAMES=/data/local/tmp/gpu/panvk.json
export LD_LIBRARY_PATH=/data/local/tmp/venus
export VN_DEBUG=${VN_DEBUG:-all}
export VIRGL_LOG_LEVEL=${VIRGL_LOG_LEVEL:-debug}
setsid ./virgl_test_server --venus --no-virgl --socket-path="$R/tmp/venus/vtest.sock" \
    </dev/null >/data/local/tmp/vs.log 2>&1 &
sleep 3
echo "pid list:"
ps -A | grep virgl | grep -v grep
echo "socket:"
ls -la "$R/tmp/venus/vtest.sock" 2>&1
