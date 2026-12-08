#!/system/bin/sh
# 启动 Ubuntu ARM64 guest 验证 venus GPU 链路
# 关键点：
#  - 所有 virtio 设备都加 romfile= —— efi-virtio.rom 是 x86 的 iPXE，
#    AARCH64 UEFI 加载会报 Image type X64（无害但会拖慢）
#  - guest 内存降到 768MB：之前用 1536MB 时反复把 adbd 挤进 OOM 杀掉
#  - dns= 显式指定，slirp 读不到 Android 的 resolv.conf
D=/data/local/tmp
Q=$D/qemu-a64
V=$D/vm

for _p in $(pidof qemu-system-aarch64); do kill -9 $_p 2>/dev/null; done
sleep 1
rm -f $V/serial.log $V/qemu.log
cp $Q/share/edk2-arm-vars.fd $V/vars.fd 2>/dev/null

cd $Q || exit 1
export VK_ICD_FILENAMES=$D/gpu/panvk.json
export LD_LIBRARY_PATH=$Q:$D/venus
export VN_DEBUG=vtest
export VN_PERF=no_fence_feedback
export VTEST_SOCKET_NAME=$D/venus.sock
export RENDER_SERVER_EXEC_PATH=$D/venus/virgl_render_server
export QEMU_VENUS_NO_VREND=1
export QEMU_VENUS_KEEP_VIRGL=1

setsid ./qemu-system-aarch64 \
  -accel tcg,thread=multi,split-wx=off,tb-size=256 \
  -machine virt -cpu max -smp 2 -m 768 \
  -L $Q/share \
  -drive if=pflash,format=raw,readonly=on,file=$Q/share/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=$V/vars.fd \
  -drive if=none,file=$V/ubuntu.raw,format=raw,id=hd0,cache=unsafe \
  -device virtio-blk-pci,drive=hd0,romfile= \
  -drive if=none,file=$V/seed.img,format=raw,id=seed \
  -device virtio-blk-pci,drive=seed,romfile= \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,romfile= \
  -display egl-headless,gl=on \
  -netdev user,id=n0,hostfwd=tcp::2226-:22,dns=223.5.5.5 \
  -device virtio-net-pci,netdev=n0,romfile= \
  -serial file:$V/serial.log \
  -monitor none \
  </dev/null >$V/qemu.log 2>&1 &

sleep 6
echo "=== 进程 ==="
ps -A | grep -E "qemu|virgl_render" | grep -v grep
echo "=== qemu.log ==="
cat $V/qemu.log 2>/dev/null | head -10
echo "=== serial.log ==="
wc -c $V/serial.log 2>/dev/null
