#!/system/bin/sh
# ============================================================================
#  test-d3d9.sh —— 端到端验证 DXVK 是否真的在把 D3D9 翻译成 Vulkan 并渲染
#
#  用法（设备上，需 root）:
#      su -c 'sh /data/local/tmp/test-d3d9.sh'
#
#  前置:
#      guest chroot 里有 wine + DXVK 1.10.3 的 d3d9.dll/dxgi.dll
#      venus server 在跑（gpu/scripts/start-venus.sh）
#      Mali 兼容层已装（gpu/mali-compat/）
#
#  判据:
#      1. Direct3DCreate9 成功  → DXVK 的 d3d9.dll 被加载
#      2. CreateDevice 成功     → DXVK 拿到了可用的 Vulkan 设备（兼容层生效）
#      3. 读回像素接近 (0,128,255) → 真的渲染了，不只是走了个过场
#
#  失败时按顺序排查:
#      Direct3DCreate9 失败  → d3d9.dll 没找到，或 wine 环境不对
#      CreateDevice 失败     → DXVK 拒绝了 Vulkan 设备（看 DXVK_LOG_LEVEL=info）
#      像素不对              → 渲染了但没读回（WSI/readback 问题）
# ============================================================================

R=/data/data/io.github.ccch1mneyyy.dsh_app/files/runtime/rootfs
TEST=/tmp/d3dtest.exe

echo "============================================================"
echo " D3D9 端到端测试（DXVK 1.10.3 + venus + Mali 兼容层）"
echo "============================================================"

# ---------- 0. 前置检查 ----------
[ -f "$R$TEST" ] || { echo "❌ 找不到 $TEST（先推到 $R/tmp/）"; exit 1; }

echo "[0] 检查 DXVK DLL"
for d in d3d9.dll dxgi.dll; do
    found=$(find "$R" -name "$d" 2>/dev/null | head -1)
    [ -n "$found" ] && echo "    $d: $found" || echo "    $d: ❌ 未找到"
done

# ---------- 1. 跑测试 ----------
echo
echo "[1] 执行测试"
chroot "$R" /usr/bin/env \
    PATH=/usr/sbin:/usr/bin:/sbin:/bin \
    HOME=/root \
    DISPLAY=:99 \
    WINEPREFIX=/root/.wine-dxvk \
    WINEDEBUG=-all \
    VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
    VN_DEBUG=vtest \
    VTEST_SOCKET_NAME=/tmp/venus/vtest.sock \
    MESA_VK_VERSION_OVERRIDE=1.4 \
    XAGA_MALI_COMPAT=1 \
    DXVK_LOG_LEVEL=info \
    DXVK_HUD=0 \
    /usr/bin/wine "$TEST" 2>&1 | head -40

echo
echo "============================================================"
echo " 判据对照"
echo "============================================================"
echo "  Direct3DCreate9 OK + CreateDevice OK + pixel 接近 B255 G128 R0 = 通过"
echo "  任何一步失败，看上面的 hr= 错误码与 DXVK 日志"
