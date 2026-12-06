#!/system/bin/sh
# ============================================================================
#  probe-gpu.sh —— xaga GPU 能力探测（路线 A / B 共用）
#
#  用法（设备上，需 root）:
#      su -c 'sh /data/local/tmp/probe-gpu.sh'
#
#  可选环境变量:
#      PANVK_LIB   指定 PanVK .so 路径（默认自动搜索）
#      OUT        报告输出路径（默认 /data/local/tmp/probe-report.json）
#      VULKANINFO  指定 vulkaninfo 可执行文件路径（可选）
#
#  设计目标:
#      1. 判定"厂商 Mali 驱动 vs PanVK"各自报什么 apiVersion / 扩展
#      2. 据此判定 DXVK 可用上限（2.7 需 1.3+maintenance5，3.x 需 1.4）
#      3. 输出结构化 JSON，供 build / run 脚本消费，不靠人读日志
#
#  注意: 本脚本只读，不改设备任何状态。
# ============================================================================

OUT=${OUT:-/data/local/tmp/probe-report.json}
TMP=/data/local/tmp/probe-work
rm -rf "$TMP"; mkdir -p "$TMP"

# ---------- 小工具 ----------
json_esc() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\r\n'; }

kv() {  # kv <key> <value>
    printf '  "%s": "%s",\n' "$1" "$(json_esc "$2")"
}

echo "============================================================"
echo " xaga GPU probe"
echo "============================================================"

# ---------- 1. 设备身份 ----------
DEVICE=$(getprop ro.product.device)
MODEL=$(getprop ro.product.model)
ANDROID=$(getprop ro.build.version.release)
PLATFORM=$(getprop ro.board.platform)
KERNEL=$(uname -r)
ABI=$(getprop ro.product.cpu.abi)

echo "[1] 设备: $MODEL ($DEVICE)  Android $ANDROID  $PLATFORM  kernel $KERNEL"

# ---------- 2. 内核 GPU 接口 ----------
KBASE=no; PANTHOR=no
[ -e /dev/mali0 ]   && KBASE=yes
[ -e /dev/panthor ] && PANTHOR=yes

MALI_VER=""
if [ -r /sys/class/misc/mali0/device/gpuinfo ]; then
    MALI_VER=$(cat /sys/class/misc/mali0/device/gpuinfo 2>/dev/null | head -1)
fi
if [ -z "$MALI_VER" ] && [ -r /sys/devices/platform/soc/*mali*/gpuinfo ]; then
    MALI_VER=$(cat /sys/devices/platform/soc/*mali*/gpuinfo 2>/dev/null | head -1)
fi

echo "    /dev/mali0=$KBASE  /dev/panthor=$PANTHOR  gpuinfo=${MALI_VER:-unknown}"

# GLES 字符串（SurfaceFlinger 一定打印，最可靠的 GPU 标识）
GLES=$(dumpsys SurfaceFlinger 2>/dev/null | grep -m1 '^GLES:' | sed 's/^GLES: *//')
echo "    GLES: ${GLES:-unknown}"

# ---------- 3. 厂商 Vulkan 驱动 ----------
VENDOR_ICD=""
for c in /vendor/lib64/hw/vulkan.mali.so /vendor/lib64/hw/vulkan.mt6895.so \
         /vendor/lib64/libGLES_mali.so; do
    [ -e "$c" ] && { VENDOR_ICD=$c; break; }
done
VENDOR_REAL=$(readlink -f "$VENDOR_ICD" 2>/dev/null || echo "$VENDOR_ICD")
echo "[2] 厂商 Vulkan: ${VENDOR_REAL:-未找到}"

# ---------- 4. PanVK ----------
PANVK=""
if [ -n "$PANVK_LIB" ] && [ -e "$PANVK_LIB" ]; then
    PANVK=$PANVK_LIB
else
    for c in /data/local/tmp/gpu/libvulkan_panfrost.so \
             /data/local/tmp/libvulkan_panfrost.so \
             /data/adb/modules/*/system/lib64/libvulkan_panfrost.so; do
        [ -e "$c" ] && { PANVK=$c; break; }
    done
fi
echo "[3] PanVK: ${PANVK:-未安装（先推 panvk-kbase-android 的 libvulkan_panfrost.so）}"

# ---------- 5. vulkaninfo 探测 ----------
# 优先用调用者指定的；否则在常见位置找
VKINFO=""
if [ -n "$VULKANINFO" ] && [ -x "$VULKANINFO" ]; then
    VKINFO=$VULKANINFO
else
    for c in /data/local/tmp/vulkaninfo /data/local/tmp/gpu/vulkaninfo \
             /data/local/tmp/probe-work/vulkaninfo; do
        [ -x "$c" ] && { VKINFO=$c; break; }
    done
fi

probe_icd() {  # probe_icd <标签> <ICD json 路径或空>
    label=$1; icd=$2
    if [ -z "$VKINFO" ]; then
        echo "    [$label] 跳过：没有 vulkaninfo"
        return 1
    fi
    if [ -n "$icd" ]; then
        VK_ICD_FILENAMES="$icd" "$VKINFO" > "$TMP/$label.txt" 2>"$TMP/$label.err"
    else
        "$VKINFO" > "$TMP/$label.txt" 2>"$TMP/$label.err"
    fi
    rc=$?
    if [ $rc -ne 0 ] || [ ! -s "$TMP/$label.txt" ]; then
        echo "    [$label] 失败 rc=$rc  $(head -2 "$TMP/$label.err" 2>/dev/null | tr '\n' ' ')"
        return 1
    fi
    echo "    [$label] OK ($(wc -l < "$TMP/$label.txt") 行)"
    return 0
}

# 构造 PanVK 的临时 ICD 描述（指向真实路径）
PANVK_JSON=""
if [ -n "$PANVK" ]; then
    PANVK_DIR=$(dirname "$PANVK")
    PANVK_JSON=$TMP/panvk.json
    cat > "$PANVK_JSON" <<EOF
{
  "file_format_version": "1.0.1",
  "ICD": {
    "api_version": "1.4.0",
    "library_arch": "64",
    "library_path": "$PANVK"
  }
}
EOF
fi

echo "[4] Vulkan 探测"
VENDOR_OK=no; PANVK_OK=no
[ -n "$VENDOR_ICD" ] && probe_icd vendor ""      && VENDOR_OK=yes
[ -n "$PANVK_JSON" ] && probe_icd panvk  "$PANVK_JSON" && PANVK_OK=yes

# ---------- 6. 从 vulkaninfo 输出提取关键字段 ----------
# 兼容 vulkaninfo 的多种输出布局；找不到就留空
extract() {  # extract <file> <正则>
    [ -r "$1" ] || { echo ""; return; }
    grep -m1 -oE "$2" "$1" 2>/dev/null | head -1
}

api_of() {
    # apiVersion 常见形态: apiVersion = 4202653 (1.4.13) 或 apiVersion: 1.4.13
    f=$1
    v=$(grep -m1 -oE 'apiVersion[^0-9]*[0-9]+\.[0-9]+\.[0-9]+' "$f" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')
    [ -z "$v" ] && v=$(grep -m1 -oE 'apiVersion *= *[0-9]+' "$f" 2>/dev/null | grep -oE '[0-9]+$')
    echo "$v"
}

drv_of() {
    f=$1
    d=$(grep -m1 -iE 'driverName|driverInfo' "$f" 2>/dev/null | sed 's/^[^=:]*[=:] *//' | tr -d '\r')
    echo "$d"
}

dev_of() {
    f=$1
    d=$(grep -m1 -iE 'deviceName' "$f" 2>/dev/null | sed 's/^[^=:]*[=:] *//' | tr -d '\r')
    echo "$d"
}

V_API=$(api_of "$TMP/vendor.txt")
V_DEV=$(dev_of "$TMP/vendor.txt")
V_DRV=$(drv_of "$TMP/vendor.txt")
P_API=$(api_of "$TMP/panvk.txt")
P_DEV=$(dev_of "$TMP/panvk.txt")
P_DRV=$(drv_of "$TMP/panvk.txt")

# 扩展存在性（vulkaninfo 的 VkPhysicalDeviceProperties / 扩展列表）
has_ext() {  # has_ext <file> <extname>
    [ -r "$1" ] || return 1
    grep -q "$2" "$1" 2>/dev/null
}

V_M5=no; V_R2=no; V_DFD=no
has_ext "$TMP/vendor.txt" VK_KHR_maintenance5   && V_M5=yes
has_ext "$TMP/vendor.txt" VK_EXT_robustness2    && V_R2=yes
has_ext "$TMP/vendor.txt" VK_EXT_external_memory_dma_buf && V_DFD=yes

P_M5=no; P_R2=no; P_DFD=no
has_ext "$TMP/panvk.txt" VK_KHR_maintenance5   && P_M5=yes
has_ext "$TMP/panvk.txt" VK_EXT_robustness2    && P_R2=yes
has_ext "$TMP/panvk.txt" VK_EXT_external_memory_dma_buf && P_DFD=yes

echo "[5] 能力摘要"
echo "    厂商: api=${V_API:-?} m5=$V_M5 r2=$V_R2 dma_buf_export=$V_DFD  dev=${V_DEV:-?}"
echo "    PanVK: api=${P_API:-?} m5=$P_M5 r2=$P_R2 dma_buf_export=$P_DFD  dev=${P_DEV:-?}"

# ---------- 7. DXVK 可用上限判定 ----------
# DXVK 2.7+ 需 Vulkan 1.3 + VK_KHR_maintenance5
# DXVK 3.x  需 Vulkan 1.4
dxvk_ceiling() {  # dxvk_ceiling <api> <m5>
    api=$1; m5=$2
    case "$api" in
        1.4*) [ "$m5" = yes ] && echo "3.x" || echo "2.7" ;;
        1.3*) [ "$m5" = yes ] && echo "2.7" || echo "2.0" ;;
        1.2*) echo "1.10" ;;
        1.1*) echo "1.10" ;;
        *)    echo "unknown" ;;
    esac
}
V_CEIL=$(dxvk_ceiling "$V_API" "$V_M5")
P_CEIL=$(dxvk_ceiling "$P_API" "$P_M5")
echo "    DXVK 上限: 厂商=$V_CEIL  PanVK=$P_CEIL"

# ---------- 8. 结论 ----------
verdict="unknown"
if [ "$P_API" = "1.4.0" ] || echo "$P_API" | grep -q '^1\.4'; then
    [ "$P_M5" = yes ] && [ "$P_R2" = yes ] && verdict="panvk_ready_dxvk3" || verdict="panvk_partial"
elif echo "$P_API" | grep -q '^1\.3'; then
    [ "$P_M5" = yes ] && verdict="panvk_ready_dxvk27" || verdict="panvk_needs_downgrade"
elif [ "$PANVK_OK" = no ]; then
    verdict="panvk_unavailable"
fi

echo "[6] 结论: $verdict"

# ---------- 9. 输出 JSON ----------
{
  printf '{\n'
  kv "generated" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  kv "device" "$DEVICE"
  kv "model" "$MODEL"
  kv "android" "$ANDROID"
  kv "platform" "$PLATFORM"
  kv "kernel" "$KERNEL"
  kv "abi" "$ABI"
  kv "gles" "$GLES"
  kv "mali_gpuinfo" "$MALI_VER"
  kv "kbase" "$KBASE"
  kv "panthor" "$PANTHOR"
  kv "vendor_icd" "$VENDOR_REAL"
  kv "vendor_api" "$V_API"
  kv "vendor_device" "$V_DEV"
  kv "vendor_driver" "$V_DRV"
  kv "vendor_m5" "$V_M5"
  kv "vendor_r2" "$V_R2"
  kv "vendor_dma_buf_export" "$V_DFD"
  kv "vendor_dxvk_ceiling" "$V_CEIL"
  kv "panvk_lib" "$PANVK"
  kv "panvk_api" "$P_API"
  kv "panvk_device" "$P_DEV"
  kv "panvk_driver" "$P_DRV"
  kv "panvk_m5" "$P_M5"
  kv "panvk_r2" "$P_R2"
  kv "panvk_dma_buf_export" "$P_DFD"
  kv "panvk_dxvk_ceiling" "$P_CEIL"
  kv "verdict" "$verdict"
  printf '  "notes": []\n'
  printf '}\n'
} > "$OUT"

echo
echo "报告: $OUT"
cat "$OUT"
