#!/system/bin/sh
# 用法: sh boot-venus-hostmem.sh <hostmem> <tag>
# 测试不同 hostmem 下 venus 是否能正常启动 guest
HM="${1:-256M}"
TAG="${2:-$HM}"
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm
LOG=$V/sfd.log

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
sleep 2
rm -f "$LOG"
cp $Q/share/edk2-arm-vars.fd $V/vars-hm.fd 2>/dev/null

cd $Q || exit 1
export VK_ICD_FILENAMES=$D/gpu/panvk.json
export LD_LIBRARY_PATH=$Q:$D/venus
export VN_DEBUG=vtest
export VN_PERF=no_fence_feedback
export VTEST_SOCKET_NAME=$D/venus.sock
export RENDER_SERVER_EXEC_PATH=$D/venus/virgl_render_server
export QEMU_VENUS_NO_VREND=1
export VKR_PREFER_OPAQUE=1
export VKR_ALLOW_ZERO_SIZE_FD=1

setsid ./qemu-system-aarch64 \
  -accel tcg,thread=multi,split-wx=off,tb-size=64 \
  -machine virt -cpu max -smp 2 -m 768 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars-hm.fd \
  -drive if=none,file=$V/u2510.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -drive if=none,file=$V/seed.img,format=raw,id=seed \
  -device virtio-blk-pci,drive=seed,romfile= \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=$HM,romfile= \
  -display egl-headless,gl=on \
  -netdev user,id=n0,hostfwd=tcp::2231-:22,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$LOG \
  -monitor none \
  </dev/null >$V/qfd.log 2>&1 &

sleep 5
P=$(pidof qemu-system-aarch64)
echo "hostmem=$HM tag=$TAG pid=$P"
head -4 $V/qfd.log 2>/dev/null
