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
LOG=$V/sysdrv.log

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
for _p in $(pidof virgl_render_server); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f "$LOG" $V/qsysdrv.log
cp $Q/share/edk2-arm-vars.fd $V/vars-sysdrv.fd 2>/dev/null

cd $Q || exit 1
# 关键：不导出 VK_ICD_FILENAMES，让 libvulkan 走系统默认 ICD（/vendor/lib64/hw/vulkan.mali.so）
unset VK_ICD_FILENAMES
export LD_LIBRARY_PATH=$Q:$D/venus
export VN_DEBUG=vtest
export VN_PERF=no_fence_feedback
export VTEST_SOCKET_NAME=$D/venus.sock
export RENDER_SERVER_EXEC_PATH=$D/venus/virgl_render_server
export QEMU_VENUS_NO_VREND=1

setsid ./qemu-system-aarch64 \
  -accel tcg,thread=multi,split-wx=off,tb-size=256 \
  -machine virt -cpu max -smp 2 -m 768 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars-sysdrv.fd \
  -drive if=none,file=$V/u2510.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -drive if=none,file=$V/seed.img,format=raw,id=seed \
  -device virtio-blk-pci,drive=seed,romfile= \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=$HM,romfile= \
  -display egl-headless,gl=on \
  -netdev user,id=n0,hostfwd=tcp::2229-:22,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$LOG \
  -monitor none \
  </dev/null >$V/qsysdrv.log 2>&1 &

sleep 6
P=$(pidof qemu-system-aarch64)
echo "hostmem=$HM tag=$TAG pid=$P"
echo "--- qemu log ---"
head -8 $V/qsysdrv.log 2>/dev/null
echo "--- serial ---"
wc -c $LOG 2>/dev/null
