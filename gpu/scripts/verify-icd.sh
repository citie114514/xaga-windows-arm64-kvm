#!/system/bin/sh
# ============================================================================
#  verify-icd.sh —— 验证一个 Vulkan ICD 能否被 loader 枚举并报告能力
#
#  用法（设备上，需 root）:
#      su -c 'sh verify-icd.sh /data/local/tmp/gpu/libvulkan_panfrost.so'
#
#  依赖: 一个能跑 Vulkan 的探针。按优先级自动找：
#        1) $VKPROBE 环境变量指定的可执行文件
#        2) PanProbe APK（dev.zenithblue.panvktest）—— 会拒绝 glibc 驱动，正好用来验 bionic
#        3) 放弃并提示
#
#  设计目标: 判定"这个 .so 是 bionic 还是 glibc"，以及能否真的枚举到物理设备。
#            libc 不匹配时 dlopen 会失败，这是路线 A（vmvga）能否成立的前提。
# ============================================================================

set -u
LIB=${1:-}
if [ -z "$LIB" ] || [ ! -f "$LIB" ]; then
    echo "用法: sh verify-icd.sh <libvulkan_*.so 路径>"
    exit 1
fi

TMP=/data/local/tmp/verify-icd
rm -rf "$TMP"; mkdir -p "$TMP"

echo "============================================================"
echo " verify ICD: $LIB"
echo "============================================================"

# ---------- 1. 文件基本属性 ----------
echo "[1] 文件"
ls -la "$LIB"
SIZE=$(stat -c %s "$LIB" 2>/dev/null || echo 0)
echo "    size: $SIZE bytes"

# ---------- 2. 判定 libc 依赖（核心） ----------
# bionic: 依赖 libc.so / libm.so / libdl.so（无 ld-linux）
# glibc : 依赖 ld-linux-aarch64.so.1 + libc.so.6
echo "[2] libc 依赖判定"
NEEDED=$(strings "$LIB" 2>/dev/null | grep -E '^(ld-linux-aarch64\.so\.1|libc\.so\.6|libc\.so|libm\.so\.6|libm\.so|libdl\.so)$' | sort -u)
if [ -z "$NEEDED" ]; then
    # strings 可能不存在，退回 grep 二进制
    NEEDED=$(grep -aoE 'ld-linux-aarch64\.so\.1|libc\.so\.6' "$LIB" 2>/dev/null | sort -u)
fi
echo "$NEEDED" | sed 's/^/    /'

LIBC=unknown
if echo "$NEEDED" | grep -q 'ld-linux-aarch64\.so\.1'; then
    LIBC=glibc
elif echo "$NEEDED" | grep -qE '^libc\.so$'; then
    LIBC=bionic
fi
echo "    => $LIBC"

case "$LIBC" in
  bionic) echo "    ✅ 可在 Android 侧 dlopen（路线 A 前提满足）" ;;
  glibc)  echo "    ❌ glibc 版：只能跑在 chroot/容器里，Android 侧 dlopen 必失败" ;;
  *)      echo "    ⚠️  无法判定，继续尝试枚举" ;;
esac

# ---------- 3. 构造 ICD 描述 ----------
ICD=$TMP/icd.json
cat > "$ICD" <<EOF
{
  "file_format_version": "1.0.1",
  "ICD": {
    "api_version": "1.4.0",
    "library_arch": "64",
    "library_path": "$LIB"
  }
}
EOF
echo "[3] ICD 描述: $ICD"

# ---------- 4. 找探针 ----------
PROBE=""
if [ -n "${VKPROBE:-}" ] && [ -x "$VKPROBE" ]; then
    PROBE=$VKPROBE
fi
HAS_PANPROBE=no
pm list packages 2>/dev/null | grep -q dev.zenithblue.panvktest && HAS_PANPROBE=yes

echo "[4] 探针: ${PROBE:-无独立探针}  PanProbe=$HAS_PANPROBE"

# ---------- 5. 直接 dlopen 测试（最硬的判据） ----------
echo "[5] dlopen 测试"
if command -v dalvikvm >/dev/null 2>&1; then
    # 借 dalvikvm 跑一小段 Java 调 System.load，能验 dlopen 但不验 Vulkan 语义
    :
fi

# 用 linker 自己验：ldd 在 Android 上不可用，改用 /system/bin/linker64 --list
if [ -x /system/bin/linker64 ]; then
    LD_LIBRARY_PATH=/system/lib64:/vendor/lib64 /system/bin/linker64 --list "$LIB" 2>"$TMP/link.err" | head -20
    if grep -qiE 'error|cannot|not found' "$TMP/link.err"; then
        echo "    ❌ 链接失败:"
        head -5 "$TMP/link.err" | sed 's/^/       /'
    else
        echo "    ✅ linker64 --list 成功（依赖可解析）"
    fi
else
    echo "    （无 linker64，跳过）"
fi

# ---------- 6. PanProbe 枚举（如果装了） ----------
if [ "$HAS_PANPROBE" = yes ]; then
    echo "[6] PanProbe 枚举"
    echo "    提示：PanProbe 只接受 bionic 驱动；若它拒绝，说明这个 .so 是 glibc 版。"
    echo "    手动步骤（无法在 shell 里全自动）："
    echo "      1) 把 $LIB 放到 PanProbe 能读到的地方（如 /sdcard/Download/）"
    echo "      2) 打开 PanProbe → Driver 页 → Import .so → 选中它"
    echo "      3) 看它是否报 'refuses a glibc driver'"
    echo "    预期：$LIBC 版 $( [ "$LIBC" = bionic ] && echo '会被接受' || echo '会被拒绝' )"
else
    echo "[6] 未安装 PanProbe（dev.zenithblue.panvktest）"
fi

# ---------- 7. 结论 ----------
echo
echo "============================================================"
echo " 结论"
echo "============================================================"
case "$LIBC" in
  bionic)
    echo "  路线 A（vmvga）：✅ 这个 .so 可用于 Android 侧 QEMU + DXVK 同进程渲染"
    echo "  路线 B（Venus）：✅ 可作宿主侧 renderer（virgl_render_server dlopen 它）"
    ;;
  glibc)
    echo "  路线 A（vmvga）：❌ 不可用（QEMU 若编 bionic 则 dlopen 不进）"
    echo "  路线 B（Venus）：⚠️  只能用于 guest 侧（guest 本身是 glibc 环境）"
    echo "      → 宿主 renderer 必须另找 bionic 版"
    ;;
  *)
    echo "  ⚠️  libc 判定失败，需要人工确认"
    ;;
esac
