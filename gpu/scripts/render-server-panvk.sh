#!/system/bin/sh
# 在私有 mount namespace 里，把 /vendor 的 Vulkan 驱动替换成 PanVK，
# 然后 exec 真正的 render server。
#
# 为什么需要这个：
#   这台是生产版 Android（ro.debuggable=0），libvulkan loader 忽略
#   VK_ICD_FILENAMES / VK_DRIVER_FILES，只按 ro.hardware.vulkan=mali
#   加载 /vendor/lib64/hw/vulkan.mali.so。
#   而厂商 Mali 驱动不能导出 dma_buf，venus 就没法给 guest 提供 blob。
#   PanVK 能导出，但装不进来。
#
#   用 mount namespace + bind mount 就能只对 render server 这一个进程
#   替换驱动，不影响系统其它部分（进程退出后自动消失）。
#
# 实测（vkprobe）：替换前 api=1.1.177（厂商），替换后 api=1.4.363（PanVK）。

exec unshare -m /system/bin/sh -c '
    mount --bind /data/local/tmp/venus/panvk/libvulkan_panfrost.so \
                  /vendor/lib64/hw/vulkan.mali.so 2>/dev/null
    exec /data/local/tmp/venus/virgl_render_server "$@"
' sh "$@"
