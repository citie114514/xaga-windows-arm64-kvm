#!/system/bin/sh
# 直接引导内核（绕过 UEFI/GRUB），显式 console=ttyAMA0
# 用来判断 guest 内核在 venus 设备下到底是否还活着
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm
LOG=$V/ser-k.log

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f "$LOG"

cd $Q || exit 1
export VK_ICD_FILENAMES=$D/gpu/panvk.json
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
  -kernel $V/vmlinuz \
  -initrd $V/initrd \
  -append "console=ttyAMA0 earlycon=pl011,0x9000000 root=/dev/vda1 rw loglevel=7" \
  -drive if=none,file=$V/u2510.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,romfile= \
  -display egl-headless,gl=on \
  -serial file:$LOG \
  -monitor none \
  </dev/null >$V/qemu-k.log 2>&1 &

sleep 6
echo "pid=$(pidof qemu-system-aarch64)"
head -3 $V/qemu-k.log 2>/dev/null
wc -c $LOG 2>/dev/null
