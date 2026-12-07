#!/system/bin/sh
# 在 guest chroot 里跑 D3D9 测试（DXVK 1.10.3 + venus + Mali 兼容层）
R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
chroot "$R" /usr/bin/env \
    PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    HOME=/wineprefix \
    WINEPREFIX=/wineprefix \
    TMPDIR=/wineprefix/tmp \
    WINEDEBUG=-all \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
    VN_DEBUG=vtest \
    VTEST_SOCKET_NAME=/tmp/venus/vtest.sock \
    MESA_VK_VERSION_OVERRIDE=1.4 \
    XAGA_MALI_COMPAT=1 \
    DXVK_LOG_LEVEL=info \
    WINEDLLPATH=/usr/lib/aarch64-linux-gnu/wine \
    LD_LIBRARY_PATH=/usr/lib/aarch64-linux-gnu/wine/aarch64-unix:/usr/lib/aarch64-linux-gnu \
    bash -c '
cd /d3dtest || exit 1
export WINEDLLOVERRIDES="d3d9,d3d11,dxgi=n"
echo "=== wine 版本 ==="
/usr/lib/wine/wine64 --version 2>&1 | head -1
echo "=== 首次初始化 prefix（可能较慢）==="
/usr/lib/wine/wine64 wineboot -i >/tmp/wineboot.log 2>&1
echo "wineboot rc=$?"
echo "=== 跑 D3D9 测试 ==="
/usr/lib/wine/wine64 ./d3dtest.exe 2>&1 | head -40
'
