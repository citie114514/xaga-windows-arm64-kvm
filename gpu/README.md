# GPU 加速子系统

xaga（MT6895 / Mali-G610 MC6 / Android 15）上的两条**互不通用**的 GPU 加速路线。

| 路线 | guest | 渲染进程模型 | 宿主 GPU 后端 | 状态 |
|---|---|---|---|---|
| **A · vmvga** | x86 Win7 / Vista | QEMU 进程内 `dlopen` DXVK → Vulkan | PanVK（bionic） | G1 闸门 ✅ / QEMU+DXVK 待编 |
| **B · Venus** | ARM64 Win11 / Linux | guest DXVK → venus ICD ↔ socket ↔ 宿主 render server | PanVK（bionic） | **B2 ✅ 已打通** / B3 待验 |

## B2 闸门：已通过（2026-12-07 实测）

guest venus ICD → vtest socket → 宿主 bionic virglrenderer → PanVK → Mali-G610，全链路跑通：

```
deviceName = Virtio-GPU Venus (Mali-G610 MC6)
driverID   = DRIVER_ID_MESA_VENUS
vkcube     = Selected GPU 0: Virtio-GPU Venus (Mali-G610 MC6)
```

完整记录见 [`scripts/probe-report-2026-12-07-venus.json`](scripts/probe-report-2026-12-07-venus.json)。
编译宿主侧的七个坑与 AHB 补丁要点见 [`docs/10`](../docs/10-kvm-arm64-venus.md) 第 2.5 节。

**当前限制**：guest 侧 apiVersion 只报 1.1.177（guest mesa 25.2.8 的 virtio ICD 上限，不是 Mali 能力上限）。要让 DXVK 可用需报 1.3 + `VK_KHR_maintenance5`。

---

## G1 闸门：已通过（2026-12-06 实测）

PanVK 在 xaga（MT6895 / Mali-G610 v10 / kernel 5.10.247）上**完全可用**：

```
I MESA: kbase: CSF driver, uAPI version 1.18, page_size=4096
I MESA: panvk: gpu_id 0xa8670000 variant 0 arch v10 model Mali-G610
I MESA: kbase: queue_group_create layout=32 bytes, 1 CS
I MESA: kbase: tiler_heap_init layout=16 bytes
I PanProbe: PANPROBE_RESULT driver=Mesa 26.3.0-devel (git-795ca7ff3e, p0175) pass=41 fail=0 skip=0
```

驱动 `panvk-kbase-v26.3.1`（sha256 `62c2b3f9…`，bionic），探针 PanProbe 1.3.2（sha256 `104801b5…`）。
完整记录见 [`scripts/probe-report-2026-12-06.json`](scripts/probe-report-2026-12-06.json)。

> `panvk-kbase-android` 上游把 G610 标为 "Untested here" —— 本次实测填补该空白。

两条路线**共用同一份 PanVK ICD 与同一个探测脚本**，但运行在不同的 libc 域，永不互相 `dlopen`。

---

## 为什么必须分成两条

xaga 上 GPU 加速的真正分水岭不是 GPU 型号，也不是 DXVK 版本，而是 **libc ABI**：

- **路线 A（vmvga）**：QEMU、DXVK、Vulkan loader、ICD 全部在**同一个进程**里。宿主 QEMU 若用 glibc，就 `dlopen` 不进 bionic 的 Mali/PanVK 驱动 → 必崩。所以 **QEMU 与 DXVK 都必须编成 bionic**。
- **路线 B（Venus）**：guest 侧 venus ICD（glibc）通过 socket 与宿主 `virgl_render_server`（bionic）通信，**进程隔离天然解决 ABI 问题**。

这也是为什么 AtlasVM 的 vmvga 方案在 xaga 上抄不过来：它带的是 **glibc 版 `libvulkan_freedreno.so`**（链接 `ld-linux-aarch64.so.1`），只认 Adreno；Mali 没有 glibc 版驱动。

---

## 硬约束（先说清楚，省得白干）

1. **xaga 内核只有 `mali_kbase`，没有 `panthor`**。所以上游 PanVK（走 panthor DRM ioctl）用不了，只能用 `panvk-kbase-android` 那种直接对 `/dev/mali0` 的移植版。
2. **厂商 Mali 驱动只能 import dma-buf，不能 export**（DroidHost 实测 `dma_buf features 0x4`）。这堵死 Venus 路线用厂商驱动当 renderer 的可能，但 **PanVK advertise 了 `VK_EXT_external_memory_dma_buf`**，能导出。
3. **路线 A 反而不需要导出能力**——vmvga 的 DXVK 与 Vulkan 同进程，只要有一个 DXVK 能接受的驱动就行。这是 Mali 上唯一绕开导出缺陷的 3D 方案。
4. **vmvga 对 ARM64 guest 无效**：VMware 没有 ARM64 版 SVGA3D 驱动（Broadcom 官方文档明确）。路线 A 只能配 x86 guest。
5. **Android EGL 缺 `EGL_EXT_image_dma_buf_import`**：零拷贝 AHB 呈现不可行，只能走 `wl_shm` CPU 拷贝 / VNC。

---

## 目录

```
gpu/
├── README.md                  本文件
├── icd/                       ICD 描述文件
│   ├── panvk-bionic.json        宿主侧：PanVK on /dev/mali0
│   └── venus-glibc.json         guest 侧：venus over vtest socket
├── patches/                   必须应用的补丁（每份都标出处）
├── build/                     交叉编译脚本
└── scripts/                   真机运行/探测脚本
```

---

## 先跑闸门

### G1：PanVK 能不能跑（一键）

```bash
# 一次性准备（PC 上）
curl -L --ssl-no-revoke -o PanProbe-v1.3.2.apk \
  https://github.com/zenithblue-oss/panprobe/releases/download/panprobe-v1.3.2/PanProbe-v1.3.2.apk
adb install -r PanProbe-v1.3.2.apk

# 跑闸门（设备上，需 root）
adb push gpu/scripts/gate-g1.sh /data/local/tmp/
adb shell su -c 'sh /data/local/tmp/gate-g1.sh'
```

判据（全部通过才算 G1 通过）：

| # | 判据 | 通过值 | 不通过的含意 |
|---|---|---|---|
| 1 | kbase 走 CSF | `CSF driver` | 走了 JM fallback，G610 的 CSF 路径要自己补 |
| 2 | `queue_group_create` layout | `32` | `40`/`112` = 用了 fallback 布局 |
| 3 | `tiler_heap_init` layout | `16` | 同上 |
| 4 | GPU 识别 | `arch v10` + `Mali-G610` | 驱动不认这颗 GPU |
| 5 | PanProbe | `pass=41 fail=0` | 具体失败项见 logcat |

### 能力探测（细分）

```bash
adb push gpu/scripts/probe-gpu.sh /data/local/tmp/
adb shell su -c 'sh /data/local/tmp/probe-gpu.sh'
```

输出 `probe-report.json`，含厂商驱动与 PanVK 的 `apiVersion` / 扩展差异，供后续脚本消费。

### 离线判定 libc（不用设备）

```bash
bash gpu/build/build-panvk-check.sh gpu/releases/panvk.so
```

判 bionic / glibc —— 这决定这个 `.so` 能不能被 Android 侧 `dlopen`，是路线 A 成立的前提。

---

## 决策树

```
probe-gpu.sh 输出
│
├─ PanVK 枚举失败 ────────────────► 记录 CSF uAPI 日志，评估是否要自己补 G610 路径
│
├─ PanVK apiVersion ≥ 1.3
│   ├─ 有 maintenance5 + robustness2
│   │   ├─ 想要 x86 Windows ──────► 路线 A（vmvga + DXVK 2.7）
│   │   └─ 想要 ARM64 Windows ────► 路线 B（B1 2D 立刻可交付，B2/B3 分阶段）
│   └─ 缺 maintenance5 ──────────► DXVK 降级链 2.7 → 2.0 → 1.10
│
└─ 只有厂商 Mali 可用
    └─ 路线 A 仍可行（vmvga 不需要导出）；路线 B 的 Venus 会卡在导出
```

---

## 文档

- [`docs/09-tcg-x64-vmvga.md`](../docs/09-tcg-x64-vmvga.md) — 路线 A 完整流程
- [`docs/10-kvm-arm64-venus.md`](../docs/10-kvm-arm64-venus.md) — 路线 B 三档（B1/B2/B3）

---

## 许可

本目录下代码、脚本与文档沿用仓库的 MIT。

`patches/` 下的第三方补丁保留其原始许可与作者署名（逐份在文件头标注）。
`icd/` 下仅为 JSON 描述文件，不含任何厂商二进制。
