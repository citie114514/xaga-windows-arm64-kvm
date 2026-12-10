#!/system/bin/sh
# venus + 系统 libvulkan（Mali 厂商驱动）—— 验证无 root 路线
# 与 boot-venus-2510.sh 唯一区别：不设置 VK_ICD_FILENAMES
# 目的：证明 venus 可以直接吃系统 /vendor 的 Mali Vulkan 驱动，
#       不需要随包分发 PanVK/Turnip，从而对任意 Mali 机型通用
HM="${1:-256M}"
TAG="${2:-sysdrv}"
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm
LOG=$V/kvm-panvk.log

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
for _p in $(pidof virgl_render_server); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f "$LOG" $V/qkvm.log
cp $Q/share/edk2-arm-vars.fd $V/vars-kvm.fd 2>/dev/null

cd $Q || exit 1
# 关键：不导出 VK_ICD_FILENAMES，让 libvulkan 走系统默认 ICD（/vendor/lib64/hw/vulkan.mali.so）
unset VK_ICD_FILENAMES
export LD_LIBRARY_PATH=$Q:$D/venus
# VN_DEBUG=vtest 是 vtest 测试传输相关，virtio-gpu 路径不需要，先去掉观察
# VN_PERF=no_fence_feedback 是给 vtest 用的，virtio-gpu 下先试默认（有 fence feedback）
# 不需要文件系统 socket：QEMU 用 socketpair fork render server
# 用包装脚本：在私有 mount namespace 里把 vendor Vulkan 换成 PanVK
export RENDER_SERVER_EXEC_PATH=$D/venus/render-server-panvk.sh
export QEMU_VENUS_NO_VREND=1
export VIRGL_LOG_LEVEL=debug
export VIRGL_LOG_FILE=$V/virgl-panvk.log
# 关键：让宿主 venus 用 PanVK 当 Vulkan 后端（不是厂商 Mali）
export VK_ICD_FILENAMES=/data/local/tmp/venus/panvk/panvk.json
# AHB 的 fd 不支持 lseek，dma_buf_size 恒为 0/-1；0011 靠这个开关跳过尺寸检查
# PanVK 能正常导出 dma_buf，不需要 AHB 那一套
# export VKR_ALLOW_ZERO_SIZE_FD=1
# 0021: 绕开 ctx socket 被误关的问题
# 0021 无效（proxy_socket.c 没编进 render server），改用 0022
export VKR_RENDER_SOCKET_DUP=1
# 0026: AHB 按 OPAQUE 导入 + 让 OPAQUE 出现在 valid_fd_types
# OPAQUE 需要 minigbm_allocation=true，当前构建没开，会报
# "minigbm_allocation is not enabled" 并让 context 变 fatal
# export VKR_AHB_OPAQUE=1
# export VKR_PREFER_OPAQUE=1
# 系统 Mali 原生支持 dma_buf 导出，跳过 AHB（AHB 的 fd 不支持 lseek）
# AHB 是必需的：Android 没有 gbm，且 Mali 的 is_dma_buf_fd_export_supported 为假
# 真正的修法是不看 lseek 的尺寸（0011），而不是绕开 AHB
# Mali 不能导出 dma_buf（features=0x4），方案B不成立，回退 AHB
# export VKR_NO_AHB=1
# FORCE 会让代码跳过 AHB 分支，改用 0032 的默认 DMA_BUF 分配
# export VKR_FORCE_DMA_BUF_EXPORT=1

setsid ./qemu-system-aarch64 \
  -accel kvm -cpu host \
  -machine virt -smp 2 -m 768 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars-kvm.fd \
  -drive if=none,file=$V/u2510.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -drive if=none,file=$V/seed.img,format=raw,id=seed \
  -device virtio-blk-pci,drive=seed,romfile= \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=$HM,romfile= \
  -display egl-headless,gl=on \
  -netdev user,id=n0,hostfwd=tcp::2235-:22,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$LOG \
  -monitor none \
  </dev/null >$V/qkvm.log 2>&1 &

sleep 6
P=$(pidof qemu-system-aarch64)
echo "hostmem=$HM tag=$TAG pid=$P"
echo "--- qemu log ---"
head -8 $V/qkvm.log 2>/dev/null
echo "--- serial ---"
wc -c $LOG 2>/dev/null
