#!/system/bin/sh
# 隔离测试：2D virtio-gpu（无 gl / 无 venus），带网卡
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm
for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f $V/serial6.log
cp $Q/share/edk2-arm-vars.fd $V/vars6.fd 2>/dev/null
cd $Q || exit 1
export LD_LIBRARY_PATH=$Q
setsid ./qemu-system-aarch64 \
  -accel tcg,thread=multi,split-wx=off,tb-size=256 \
  -machine virt -cpu max -smp 2 -m 1536 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars6.fd \
  -drive if=none,file=$V/ubuntu.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -drive if=none,file=$V/seed.img,format=raw,id=seed \
  -device virtio-blk-pci,drive=seed,romfile= \
  -device virtio-gpu-pci,blob=on,hostmem=256M \
  -display egl-headless,gl=on \
  -netdev user,id=n0,hostfwd=tcp::2230-:22 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$V/serial6.log \
  -monitor none \
  </dev/null >$V/qemu6.log 2>&1 &
sleep 6
echo "pid=$(pidof qemu-system-aarch64)"
head -5 $V/qemu6.log 2>/dev/null
