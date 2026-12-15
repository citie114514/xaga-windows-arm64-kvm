# FINDING 2026-12-15：Limbo（SlugAir928437/limbo）评估 —— 可用但不是更优替代

结论：Limbo 1.0.0（QEMU 10.2.1，arm64-v8a APK）能在 xaga 上跑 KVM，
但**没有** vmvga / virgl / rutabaga 设备模型，不构成 DroidVM 10.0.2 的「更优替代」。
继续以 DroidVM 10.0.2 为基线。

---

## 1. 仓库与产物

- 仓库：https://github.com/SlugAir928437/limbo ，默认分支 `qemu-11.0.50`
- Release：`1.0.0`（Limbo-0.9.0_QEMU-10.2.1，Pre-release，2026-08-23）
- 资产：`Limbo-aarch64-arm64-v8a.apk` = 81,621,112 B（还有 x86_64/ia64 等 8 个 APK + checksums.txt）
- README 构建开关：`USE_KVM=true`、`USE_VIRGL=true`、`USE_VIRGL_VENUS=true`、`USE_PANVK=true`、`USE_DXVK=true`、`USE_EDK2=false`

## 2. APK 内实测

```
lib/arm64-v8a/libqemu-system-aarch64.so   35,868,760 B   (QEMU emulator version 10.2.1)
assets/QEMU_VERSION                       "10.2.1\n"
lib 总数 39 个（glib/gtk4/SDL2/epoxy/cairo/…，无 libvirglrenderer / 无 gfxstream / 无 vulkan）
无任何 .fd / .efi 固件（USE_EDK2=false）
```

- 直接执行 `libqemu-system-aarch64.so --version` → `Segmentation fault`（它是 ET_DYN 共享库，entry=0，靠 liblimbo.so 的 JNI `VMExecutor.start` dlopen 后调 `qemu_init`）。
- 安装：`adb install` → `INSTALL_FAILED_USER_RESTRICTED: Install canceled by user`（MIUI 限制）；`su -c "pm install -r ..."` → `Success`，包名 `com.limbo.emu.main`。
- 自写 loader（`C:\xaga-win\limbo\loader.c`，clang-18 `--target=aarch64-linux-android21 -nostdlib`，链设备 libc.so/libdl.so/libm.so）：
  `dlopen(libqemu-system-aarch64.so)` → `dlsym(qemu_init / qemu_main_loop / qemu_cleanup)` → 调用。
  QEMU 的输出经 `limbo_logutils.h` 的 `printf` 宏改道到 logcat（tag `vl.c` / `limbo_logutils.h`），
  所以 `-version` 在 logcat 里看到 `QEMU emulator version 10.2.1`。

## 3. KVM 实测

```
# 不绑核
-machine virt -accel kvm -cpu host -smp 4 -m 1024M -display none -nodefaults -serial null
→ Could not set register demuxed reg 6020000000110000 to 701fe01a (is 700fe01a)
→ Failed to put registers after init: Invalid argument
→ rc=1

# taskset f0（绑 A78 簇，与 DroidVM 脚本一致）
→ ALIVE after 6s（KVM 可用）
```

## 4. 设备模型实测（-device <name>）

| 设备 | 结果 |
|---|---|
| `vmware-svga` | ❌ `'vmware-svga' is not a valid device model name` |
| `virtio-gpu-gl-pci` | ❌ `'virtio-gpu-gl-pci' is not a valid device model name` |
| `virtio-gpu-rutabaga-pci` | ❌ `'virtio-gpu-rutabaga-pci' is not a valid device model name` |
| `virtio-gpu-pci` | ✅ OK（alive） |
| `ramfb` | ✅ OK |
| `virtio-blk-pci` | ✅ OK |
| `nvme` | ✅ OK |

（二进制里能搜到 `vmware-svga` 字符串，但设备表里没有它；`-device help` 输出经 logcat 是乱码
——release APK 的 `vprintf` 改道有 bug，源码注释里已提到该问题，新源码修了，APK 是旧构建。）

## 5. 结论

- Limbo 能作为 KVM 下的 QEMU 使用（需 `taskset f0` 绑簇，需自写 dlopen loader 或走 App UI）。
- 但设备模型与 DroidVM 10.0.2 等价（无 vmvga、无 virgl/venus、无 rutabaga），
  QEMU 版本 10.2.1 略新，不改变 Windows 11 ARM64 的 GPU 路线。
- 继续 DroidVM 10.0.2 基线（/data/local/tmp/dvm）。

## 6. 附：Limbo 启动参数（备查）

```
LD_LIBRARY_PATH=/data/local/tmp/limbo/lib
taskset f0 /data/local/tmp/limbo/limbo-loader \
  -machine virt -accel kvm -cpu host -smp 4 -m 4096M \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=<AAVMF_CODE_64M.fd> \
  -drive if=pflash,format=raw,unit=1,file=<AAVMF_VARS.fd> \
  -drive file=<disk.qcow2>,if=none,id=nv0,format=qcow2,cache=writeback,aio=threads \
  -device nvme,serial=win,drive=nv0 \
  -device virtio-gpu-pci \
  -display none -vnc 0.0.0.0:2,lossy=on -monitor tcp:127.0.0.1:4444,server=on,wait=off
```
