#!/system/bin/sh
# .4 设备（xagapro，无 KVM）上的 TCG venus 启动脚本
# 与 .236 的 boot-venus-nonroot.sh 差别：
#   - 用 qcow2 镜像（8GB raw 转压缩 qcow2 后 883MB，方便搬运）
#   - 没有 KVM，只能 TCG
#   - 不设 VK_ICD_FILENAMES：走系统自带 Mali Vulkan 驱动
HM="${1:-256M}"
TAG="${2:-tcg}"
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm
LOG=$V/tcg.log

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
for _p in $(pidof virgl_render_server); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f "$LOG" $V/qtcg.log
cp $Q/share/edk2-arm-vars.fd $V/vars-tcg.fd 2>/dev/null

cd $Q || exit 1
unset VK_ICD_FILENAMES
export LD_LIBRARY_PATH=$Q:$D/venus
export VN_PERF=no_fence_feedback
export RENDER_SERVER_EXEC_PATH=$D/venus/virgl_render_server
export QEMU_VENUS_NO_VREND=1
export VIRGL_LOG_LEVEL=debug
export VIRGL_LOG_FILE=$V/virgl.log
export VKR_ALLOW_ZERO_SIZE_FD=1
# 试 OPAQUE/AHB 路径：走 hostmem 窗口映射，绕开 dma_buf mmap 失败
# 方案A（先试）：OPAQUE/AHB 走 hostmem 窗口映射
# export VKR_PREFER_OPAQUE=1
# 方案B：不用 AHB，强制 Mali 走真 dma_buf（可 mmap、lseek 有尺寸）
export VKR_NO_AHB=1
export VKR_FORCE_DMA_BUF_EXPORT=1

setsid ./qemu-system-aarch64 \
  -accel tcg,thread=multi,split-wx=off,tb-size=256 \
  -machine virt -cpu max -smp 2 -m 768 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars-tcg.fd \
  -drive if=none,file=$V/u2510.qcow2,format=qcow2,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -drive if=none,file=$V/seed.img,format=raw,id=seed \
  -device virtio-blk-pci,drive=seed,romfile= \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=$HM,romfile= \
  -display egl-headless,gl=on \
  -netdev user,id=n0,hostfwd=tcp::2231-:22,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$LOG \
  -monitor none \
  </dev/null >$V/qtcg.log 2>&1 &

sleep 6
P=$(pidof qemu-system-aarch64)
echo "hostmem=$HM tag=$TAG pid=$P"
echo "--- qemu log ---"
head -8 $V/qtcg.log 2>/dev/null
echo "--- serial ---"
wc -c $LOG 2>/dev/null
