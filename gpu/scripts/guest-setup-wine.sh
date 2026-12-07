#!/system/bin/sh
# 在 guest chroot 里装 wine 与 DXVK 依赖
R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
chroot "$R" /usr/bin/env PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    DEBIAN_FRONTEND=noninteractive bash -c '
set -x
apt-get update -qq 2>&1 | tail -3
echo "=== UPDATE DONE ==="
apt-get install -y -qq --no-install-recommends wine64 2>&1 | tail -8
echo "=== WINE INSTALL DONE ==="
which wine wine64 2>/dev/null
wine --version 2>&1 | head -1
'
