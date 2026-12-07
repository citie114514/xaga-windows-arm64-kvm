#!/system/bin/sh
R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
chroot "$R" /usr/bin/env \
    PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/wineprefix \
    LD_LIBRARY_PATH=/usr/lib/aarch64-linux-gnu \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
    VN_DEBUG=vtest VTEST_SOCKET_NAME=/tmp/venus/vtest.sock \
    MESA_VK_VERSION_OVERRIDE=1.4 XAGA_MALI_COMPAT=1 \
    VN_PERF=no_fence_feedback timeout 40 /d3dtest/vktest2 2>&1 | head -30
