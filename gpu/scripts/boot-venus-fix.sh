#!/system/bin/sh
# venus + 厂商 Mali Vulkan + dma_heap 自行分配（0040 修复版）
# 与 boot-venus-panvk.sh 的区别：
#   1. 用我们自己新编的 libvirglrenderer.so / virgl_render_server（venus-only + dma_heap 分配）
#   2. Vulkan 后端用系统厂商 Mali 驱动（不设 VK_ICD_FILENAMES）
#   3. 不需要 root：Vulkan + dma_buf 导入已验证在 shell 用户下可用
HM="${1:-256M}"
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm
N=$D/venus2
LOG=$V/kvm-fix.log

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
for _p in $(pidof virgl_render_server) $(pidof virgl_test_server) $(pidof vtcpbridge); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f "$LOG" $V/qkvm.log
cp $Q/share/edk2-arm-vars.fd $V/vars-fix.fd 2>/dev/null

cd $Q || exit 1
unset VK_ICD_FILENAMES
# 新编的库放最前面，压过 $Q 里的旧 libvirglrenderer.so
export LD_LIBRARY_PATH=$N:$Q:$D/venus
export RENDER_SERVER_EXEC_PATH=$N/virgl_render_server
export QEMU_VENUS_NO_VREND=1
export VIRGL_LOG_LEVEL=debug
export VIRGL_LOG_FILE=$V/virgl-fix.log

setsid ./qemu-system-aarch64 \
  -accel kvm -cpu host \
  -machine virt -smp 2 -m 768 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars-fix.fd \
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
echo "hostmem=$HM pid=$(pidof qemu-system-aarch64)"
echo "--- qemu stderr ---"
head -10 $V/qkvm.log 2>/dev/null
echo "--- virgl log ---"
tail -10 $V/virgl-fix.log 2>/dev/null
