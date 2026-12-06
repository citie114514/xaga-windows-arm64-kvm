#!/system/bin/sh
# 启动 venus render server，用 setsid 脱离 adb shell 会话
R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
pkill -f virgl_test_server 2>/dev/null
sleep 1
rm -f "$R/tmp/venus/vtest.sock"
mkdir -p "$R/tmp/venus"
chmod 777 "$R/tmp/venus"
cd /data/local/tmp/venus || exit 1
export VK_ICD_FILENAMES=/data/local/tmp/gpu/panvk.json
export LD_LIBRARY_PATH=/data/local/tmp/venus
export VN_DEBUG=vtest
export VN_PERF=no_fence_feedback
setsid ./virgl_test_server --venus --no-virgl --socket-path="$R/tmp/venus/vtest.sock" \
    </dev/null >/data/local/tmp/vs.log 2>&1 &
echo "launched pid=$!"
