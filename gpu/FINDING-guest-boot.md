# guest 启动失败的两个真实根因（已定位，待验证）

> 2026-12-08。Ubuntu ARM64 cloud image 在 QEMU/TCG 上启动失败，
> 串口只剩一句 `Image type X64 can't be loaded on AARCH64 UEFI system.`
> 两个根因都在本地文件里查清了，与手机无关。

---

## 根因①：`efi-virtio.rom` 是 x86 的 UEFI 驱动

### 现象

串口输出：

```
UEFI firmware (version edk2-stable202408-prebuilt)
ArmTrngLib could not be correctly initialized.
Error: Image at 0009FD66000 start failed: Not Found
Error: Image at 0009FC8E000 start failed: Unsupported
Error: Image at 0009FC13000 start failed: Not Found
Tpm2SubmitCommand - Tcg2 - Not Found
Image type X64 can't be loaded on AARCH64 UEFI system.
```

### 证据

镜像本身没问题 —— 用 FAT32 解析器读了 EFI 分区：

```
part14: LBA 2048..204800 [EFI]
=== /EFI/BOOT ===
  FILE BOOTAA64.EFI      clus=9133  size=987336   ← 正确的 AARCH64 引导器
  FILE fbaa64.efi        clus=11062 size=90184
  FILE mmaa64.efi        clus=11239 size=884360
```

`vars` 文件也干净（只有 `BOOTAA64`，无 `BOOTX64`）。

罪魁是这个：

```
$ strings efi-virtio.rom | grep ipxe
http://ipxe.org
iPXE
iPXE

$ 解析 PCIR
efi-virtio.rom    PCIR vendor=0x1af4 dev=0x1000  size=160768
efi-e1000.rom     PCIR vendor=0x8086 dev=0x100e  size=159232
```

**QEMU 的 `efi-*.rom` 全部是 iPXE 的 x86_64 构建产物。**

`-device virtio-net-pci` 默认会带这个 ROM。AARCH64 UEFI 扫描到 PCI 设备后尝试
`LoadImage` 它，读到 PE Machine = 0x8664 (X64)，直接放弃 —— 引导停在这里。

### 修法

```bash
# 方案 A：干脆不要网卡（串口验证足够）
# 删掉 -netdev user,... 和 -device virtio-net-pci,...

# 方案 B：保留网卡但禁用 ROM
-device virtio-net-pci,netdev=n0,romfile=
```

---

## 根因②：virglrenderer 的 vrend 需要 EGL，Android 没有

### 现象

qemu.log：

```
EGL is not supported on this platform
failed to initialize vrend winsys
qemu-system-aarch64: virgl could not be initialized: -1
```

### 分析

我们要的是 **venus（Vulkan 直通）**，不需要 **vrend（GL 翻译）**。

但 QEMU 的初始化路径是：

```c
/* hw/display/virtio-gpu-virgl.c */
if (virtio_gpu_venus_enabled(g->parent_obj.conf)) {
    flags |= VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER;
}
...
ret = virgl_renderer_init(g, flags, &virtio_gpu_3d_cbs);
```

virglrenderer 内部 `virgl_renderer_init()` 会**无条件**先初始化 vrend：

```c
/* src/virglrenderer.c */
if (!state.vrend_initialized) {
    ret = vrend_renderer_init(...);       /* ← 这里需要 EGL，Android 没有 */
    ...
}
if (!state.proxy_initialized && (flags & VIRGL_RENDERER_RENDER_SERVER)) {
    ret = proxy_renderer_init(&proxy_cbs, flags | VIRGL_RENDERER_NO_VIRGL);
    ...
}
```

vrend 失败 → 整个 `virgl_renderer_init()` 返回 -1 → QEMU 放弃 → venus 根本没机会启动。

注意 `VIRGL_RENDERER_NO_VIRGL` 这个 flag 存在 —— 它正是「不要 vrend」的意思，
但 QEMU 只把它传给 proxy 子进程，没有传给主 init。

### 修法

给 virglrenderer 打补丁：venus-only 时跳过 vrend。

```c
/* src/virglrenderer.c，vrend 初始化之前 */
if (!(flags & VIRGL_RENDERER_NO_VIRGL)) {
    if (!state.vrend_initialized) {
        ret = vrend_renderer_init(...);
        ...
    }
}
```

或者退一步：让 vrend 失败只警告、不 return。

需要重新交叉编译 virglrenderer（已有 `~/xaga-gpu/prefix-virgl-static` 的构建环境）。

---

## 已排除的怀疑（都查过，不是原因）

| 怀疑 | 结论 |
|---|---|
| 镜像下成了 x86 版 | ❌ EFI 里是 `BOOTAA64.EFI`，字符串统计 arm64 569 处 |
| GPT 表损坏 | ❌ 已修（`sgdisk -e`），三个分区（rootfs/EFI/boot）完整 |
| vars 文件里残留 x86 Boot 项 | ❌ 只有 `BOOTAA64`，无 `BOOTX64` |
| UEFI 固件不对 | ❌ `edk2-aarch64-code.fd` + `edk2-arm-vars.fd` 是 QEMU 官方 aarch64 组合 |
| 端口 2222/2223 占用 | ⚠️ 是干扰项，已换成 2224 |

---

## 下一步（等手机充电）

1. **改启动脚本**：去掉网卡 或 `romfile=` —— 让 guest 真正引导到 shell
2. **打 virglrenderer 补丁**：venus-only 跳过 vrend —— 让 venus 能起来
3. 两者都完成后，在 guest 里跑 `vulkaninfo`，看是否出现 `Virtio-GPU Venus (Mali-G610)`

这两步都不需要 KVM，TCG 下就能验证。KVM 的 SVE 缺陷（见 FINDING-kvm-sve.md）
是独立的另一条线，等你决定是否动内核。
