#!/system/bin/sh
R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
chroot $R /usr/bin/env PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root bash -c '
Xvfb :99 -screen 0 800x600x24 >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!
sleep 2
export DISPLAY=:99
export VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json
export VN_DEBUG=vtest
export VTEST_SOCKET_NAME=/tmp/venus/vtest.sock
export MESA_VK_WSI_DEBUG=sw
timeout 15 vkcube --c 100 2>&1 | tail -20
echo "=== vkcube done ==="
kill $XVFB_PID 2>/dev/null
'
