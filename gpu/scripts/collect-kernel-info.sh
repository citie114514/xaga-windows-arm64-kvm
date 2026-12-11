#!/system/bin/sh
# collect-kernel-info.sh
#
# 一次性收集决定 udmabuf 模块方案可行性的全部信息。
# 在设备上以 root 运行，输出到一个文件，然后 pull 回本地分析。
#
# 用法（宿主侧）：
#   adb push gpu/scripts/collect-kernel-info.sh /data/local/tmp/
#   adb shell su -c 'sh /data/local/tmp/collect-kernel-info.sh'
#   adb pull /data/local/tmp/kernel-info.txt
#
# 设计原则：**只读**。不改任何配置、不加载任何模块、不写 /system。

OUT=/data/local/tmp/kernel-info.txt
MODDIR=/vendor/lib/modules

: > "$OUT"

sec() { echo "" >> "$OUT"; echo "===== $1 =====" >> "$OUT"; }
run() { echo "\$ $*" >> "$OUT"; "$@" >> "$OUT" 2>&1; echo "" >> "$OUT"; }

# ---------- 1. 内核身份 ----------
sec "1. 内核身份"
run uname -a
run cat /proc/version
echo "--- /proc/config.gz 是否存在 ---" >> "$OUT"
ls -la /proc/config.gz >> "$OUT" 2>&1
echo "" >> "$OUT"

# ---------- 2. 关键配置 ----------
sec "2. 关键配置（从 /proc/config.gz）"
if [ -r /proc/config.gz ]; then
  zcat /proc/config.gz | grep -E \
    "CONFIG_UDMABUF|CONFIG_MODVERSIONS|CONFIG_MODULE_SIG|CONFIG_MODULE_SIG_FORCE|CONFIG_MODULE_FORCE_LOAD|CONFIG_DEBUG_INFO_BTF|CONFIG_DMA_SHARED_BUFFER|CONFIG_MEMFD_CREATE|CONFIG_VIRTIO_DMA_SHARED_BUFFER|CONFIG_DRM_VIRTIO_GPU|CONFIG_VIRTIO_PCI" >> "$OUT" 2>&1
else
  echo "（/proc/config.gz 不可读）" >> "$OUT"
fi
echo "" >> "$OUT"

# ---------- 3. 模块目录 ----------
sec "3. 模块目录 $MODDIR"
run ls -la "$MODDIR"
echo "--- 与 virtio/dma/udmabuf 相关的模块 ---" >> "$OUT"
ls "$MODDIR" 2>/dev/null | grep -iE "virtio|udmabuf|dma|shmem|memfd" >> "$OUT" 2>&1
echo "" >> "$OUT"

# ---------- 4. 是否已有 udmabuf.ko ----------
sec "4. udmabuf 模块是否存在"
if [ -f "$MODDIR/udmabuf.ko" ]; then
  echo "*** udmabuf.ko 已存在！***" >> "$OUT"
  run modinfo "$MODDIR/udmabuf.ko"
else
  echo "udmabuf.ko 不存在（需要在别处找或自己编）" >> "$OUT"
fi
echo "" >> "$OUT"

# ---------- 5. virtio_gpu.ko 的 vermagic ----------
sec "5. virtio_gpu.ko 的 vermagic 与依赖"
for f in virtio_gpu.ko virtio-gpu.ko drm_virtio_gpu.ko virtio_pci.ko virtio_ring.ko virtio.ko; do
  if [ -f "$MODDIR/$f" ]; then
    echo "--- $f ---" >> "$OUT"
    modinfo "$MODDIR/$f" 2>/dev/null | grep -E "^(filename|version|vermagic|depends|name):" >> "$OUT" 2>&1
    echo "" >> "$OUT"
  fi
done

# ---------- 6. 已加载模块 ----------
sec "6. 已加载的模块"
run lsmod
echo "--- 其中 virtio 相关 ---" >> "$OUT"
lsmod 2>/dev/null | grep -iE "virtio|udmabuf|dma" >> "$OUT" 2>&1
echo "" >> "$OUT"

# ---------- 7. BTF（头文件最佳来源）----------
sec "7. BTF 支持情况"
if [ -f /sys/kernel/btf/vmlinux ]; then
  echo "*** BTF 可用！这是最可靠的头文件来源 ***" >> "$OUT"
  ls -la /sys/kernel/btf/vmlinux >> "$OUT" 2>&1
  echo "（可用 bpftool btf dump file /sys/kernel/btf/vmlinux format c 导出结构体）" >> "$OUT"
else
  echo "BTF 不可用（/sys/kernel/btf/vmlinux 不存在）" >> "$OUT"
fi
echo "" >> "$OUT"

# ---------- 8. udmabuf 所需符号是否在 kallsyms ----------
sec "8. udmabuf 所需符号（/proc/kallsyms）"
for s in dma_buf_export dma_buf_fd dma_buf_detach dma_buf_map_attachment \
         dma_buf_unmap_attachment dma_buf_vmap dma_buf_vunmap \
         misc_register misc_deregister sg_alloc_table_from_pages sg_free_table \
         shmem_read_mapping_page; do
  line=$(grep -m1 " $s\$" /proc/kallsyms 2>/dev/null)
  if [ -n "$line" ]; then
    echo "OK    $s  ->  $line" >> "$OUT"
  else
    echo "MISS  $s" >> "$OUT"
  fi
done
echo "" >> "$OUT"

# ---------- 9. dma_heap 现状 ----------
sec "9. /dev/dma_heap"
run ls -la /dev/dma_heap
echo "" >> "$OUT"

# ---------- 10. venus 相关设备节点 ----------
sec "10. 相关设备节点"
for d in /dev/udmabuf /dev/dri/renderD128 /dev/mali0; do
  echo "--- $d ---" >> "$OUT"
  ls -la "$d" >> "$OUT" 2>&1
done
echo "" >> "$OUT"

# ---------- 11. virtio-gpu 设备与驱动绑定 ----------
sec "11. virtio-gpu 设备状态"
echo "--- PCI 设备 ---" >> "$OUT"
ls /sys/bus/pci/devices/ 2>/dev/null | while read d; do
  v=$(cat "/sys/bus/pci/devices/$d/vendor" 2>/dev/null)
  if [ "$v" = "0x1af4" ]; then
    echo "virtio 设备: $d (vendor=$v)" >> "$OUT"
    cat "/sys/bus/pci/devices/$d/device" >> "$OUT" 2>&1
    ls -la "/sys/bus/pci/devices/$d/driver" >> "$OUT" 2>&1
  fi
done
echo "" >> "$OUT"

# ---------- 12. dmesg 里的 virtio/drm 记录 ----------
sec "12. dmesg（virtio / drm / blob）"
dmesg 2>/dev/null | grep -iE "virtio|drm.*virt|blob|udmabuf" | tail -40 >> "$OUT" 2>&1
echo "" >> "$OUT"

sec "完成"
echo "输出文件：$OUT" >> "$OUT"
wc -l "$OUT" >> "$OUT"

echo "已写入 $OUT"
