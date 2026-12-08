# ✅ 成功：guest 里 Vulkan 看到 Mali-G610（venus 全链路打通）

> 2026-12-08。这是整个项目的核心目标验证。

---

## 最终结果

在 Android 手机（Redmi Note 11T Pro+ / MT6895 / Mali-G610 MC6）上跑的
QEMU guest（Ubuntu 25.10 / 内核 6.17 / Mesa 25.2.8）里：

```
$ VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json vulkaninfo --summary

GPU0:
	apiVersion         = 1.1.177
	deviceType         = PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU
	deviceName         = Virtio-GPU Venus (Mali-G610 MC6)
	driverName         = venus
```

**`Virtio-GPU Venus (Mali-G610 MC6)`** —— guest 里的 Vulkan 应用
通过 venus 协议直通到了手机真实的 Mali GPU。

---

## 完整链路

```
guest 应用 (Vulkan)
  ↓  Mesa venus ICD (libvulkan_virtio.so)
guest 内核 virtio_gpu 驱动
  ↓  virtio-gpu 协议（capset id 4 = VENUS）
QEMU  virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M
  ↓  virglrenderer proxy（VIRGL_RENDERER_VENUS | RENDER_SERVER | NO_VIRGL）
virgl_render_server 子进程（QEMU fork）
  ↓  vkr_renderer（venus 渲染器）
PanVK（libvulkan_panfrost.so）
  ↓  /dev/mali0
Mali-G610 MC6 硬件
```

---

## 关键补丁（缺一不可）

| 编号 | 作用 | 缺了会怎样 |
|---|---|---|
| 0002 | QEMU 加 Android EGL 初始化路径 | `egl: not available on this platform` |
| 0004 | venus 时带 `VIRGL_RENDERER_NO_VIRGL` | vrend 初始化失败拖垮整个 init |
| 0005 | venus-only 时不注册 `get_egl_display` 回调 | 撞上 virglrenderer 第二段 winsys 初始化 |
| 0006 | venus-only 时不公布 VIRGL/VIRGL2 capset | guest 查 virgl capset 拿到 ILLEGAL_CMD |
| **0009** | **命令入队后立即完成 fence** | **EDK2 固件死等 fence，guest 根本起不来** |

---

## 三个最难的坑（都是这次才定位的）

### ① fence 永不完成（0009）

`virgl_renderer_create_fence()` 在 NO_VIRGL 下永远返回 EINVAL，
QEMU 只记日志不通知 guest → EDK2 固件卡在忙等循环。

**怎么找到的**：
1. QEMU trace 看到命令序列停在 `virtio_gpu_fence_ctrl`，没有 `fence_resp`
2. monitor 抓 guest PC 固定在 `0x6fdf74a8`（`mrs x0, cntvct_el0`），
   地址在 RAM 顶端 + 紧邻 `ASSERT` 字符串 → 是 EDK2 不是内核
3. screendump 帧缓冲全黑 → 不是停在启动菜单
4. 顺藤摸瓜到 virglrenderer 的 create_fence

**0008 的弯路**：在 `process_cmd` 里调 `virgl_write_fence` 无效，
因为那条命令还没进 fenceq（入队在 process_cmd 返回之后）。
0009 改成入队后调 `virtio_gpu_process_fenceq()` 才对。

### ② blob 特性必须保留

venus 需要 blob 资源做内存共享。0007 曾为了修 EDK2 卡死把
`VIRTIO_GPU_F_RESOURCE_BLOB` 隐藏掉，结果 guest 内核报 `-resource_blob`，
venus 拿不到设备。**真正修 EDK2 的是 0009，0007 是无效尝试，已改成默认关闭。**

### ③ guest 的 DNS

QEMU slirp 默认读宿主机 resolv.conf，Android 上格式不标准读不到。
`-netdev user,...,dns=223.5.5.5` 不够 —— systemd-resolved 会用
`/run/systemd/resolve/stub-resolv.conf` 覆盖。必须：
```bash
sudo rm -f /etc/resolv.conf
printf 'nameserver 223.5.5.5\n' | sudo tee /etc/resolv.conf
```
另外 apt 要加 `-o Acquire::ForceIPv4=true`（slirp 不完整支持 IPv6）。

---

## 复现步骤

```bash
# 1. 设备侧
adb shell su -c 'sh /data/local/tmp/bvnet.sh 256M test'

# 2. 端口转发
adb forward tcp:2231 tcp:2231

# 3. SSH（需先通过 cloud-init 注入公钥）
ssh -i ~/.ssh/id_ed25519 -p 2231 ubuntu@127.0.0.1

# 4. guest 侧
sudo rm -f /etc/resolv.conf
printf 'nameserver 223.5.5.5\n' | sudo tee /etc/resolv.conf
sudo apt-get -o Acquire::ForceIPv4=true update
sudo apt-get -o Acquire::ForceIPv4=true install -y mesa-vulkan-drivers vulkan-tools

# 5. 验证
sudo VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json vulkaninfo --summary
```

---

## 重要前提

这一路是 **TCG**（软件模拟）跑通的，不是 KVM。
KVM 被 MediaTek 内核的 SVE 缺陷挡着（见 `FINDING-kvm-sve.md`）。

但 **GPU 这条链路与 KVM/TCG 无关** —— virglrenderer → venus → PanVK → Mali
这段是同一套代码。KVM 修好后，GPU 部分可以直接复用。

---

## 性能说明

TCG 下 CPU 是模拟的，很慢（Ubuntu 启动约 5-8 分钟）。
GPU 部分是直通的，所以图形性能取决于 Mali 本身，不受 TCG 影响。

真要日用还得等 KVM 能用。
