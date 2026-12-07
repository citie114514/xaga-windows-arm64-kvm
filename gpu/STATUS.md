# GPU 加速进度（诚实版）

> 最后更新：2026-12-07
>
> **本文严格区分「已实测」与「待验证」。** 写代码很容易，把没验证的说成验证过才是害人。

---

## 一句话现状

**所有组件都已单独实测通过，但「KVM + GPU」这个组合还没跑过。**

缺的只是一次联合验证，不是缺代码。

---

## 逐项状态

### ✅ 已实测通过

| 项目 | 证据 | 备注 |
|---|---|---|
| **PanVK 在 xaga 上可用** | PanProbe `pass=41 fail=0 skip=0` | `kbase: CSF driver, uAPI version 1.18`、`queue_group_create layout=32` |
| **virglrenderer + Venus 编到 Android** | 99/99 目标，bionic/AArch64 | 含 AHB 分配器补丁 |
| **venus 渲染链路端到端** | `vkCreateDevice→AllocateMemory→QueueSubmit→WaitForFences` 全返回 0 | 必须 `VN_PERF=no_fence_feedback` |
| **Mali 兼容层 6 特性** | `fillModeNonSolid` 等从 false → true | 必须编 **glibc** 版给 guest 用 |
| **apiVersion 1.1 → 1.4** | `MESA_VK_VERSION_OVERRIDE=1.4` | 根因是 mesa 的 `ANDROID_STRICT` 条件编译 |
| **KVM 可用** | `KVM_GET_API_VERSION=12`、`CREATE_VM`、`CREATE_VCPU` 全成功 | .236 上实测（SukiSU root） |
| **QEMU 11.1.2 编到 Android** | `QEMU emulator version 11.1.2` 在 xaga 上运行 | 52MB，bionic |
| **QEMU 带 venus 设备** | `-device virtio-gpu-gl-pci,help` 列出 `venus=<bool>` | 参数完整 |

### ⏳ 待验证

| 项目 | 为什么还没做 | 怎么验 |
|---|---|---|
| **KVM + venus 联合** | 有 KVM 的设备（.236）掉线 | 启动 QEMU `-accel kvm -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M` |
| **guest 内 GPU 真的渲染** | 同上 | guest 里跑 `vulkaninfo` 看是否报 `Virtio-GPU Venus (Mali-G610)` |
| **Windows ARM64 3D** | 依赖上一项 + `viogpu3d` 驱动（上游仍是 draft） | 装测试签名驱动 |
| **DXVK 端到端** | wine 9.0 在 chroot 里 `double free` 崩溃 | 换 wine 10.x |
| **路线 A（vmvga + TCG）** | QEMU+DXVK 的 bionic 编译未做 | 见 `docs/09` |

### ❌ 已知不可用

| 项目 | 原因 |
|---|---|
| DXVK 2.7+ | 缺 `VK_KHR_maintenance5`，兼容层不模拟 |
| DXVK 3.x | 还要 `maintenance6` + `load_store_op_none` + `transform_feedback` |
| 零拷贝 AHB 呈现 | Android EGL 缺 `EGL_EXT_image_dma_buf_import` |
| vmvga + KVM | VMware 无 ARM64 版 SVGA3D 驱动 |

---

## 与已有工作的关系（避免重复造轮子）

| 项目 | 他们做了什么 | 我们用了什么 |
|---|---|---|
| [Bruh938/QEMUCompanion](https://github.com/Bruh938/QEMUCompanion) | QEMU 编到 Android 的全套脏活（glib 静态、shm_open 垫片、静态链接） | `build-qemu.sh` 作为基础，改造加 venus |
| [DroidHost](https://github.com/linuszz/DroidHost) | Mali + Venus 全链路 + 14 条失败史 | Mali 兼容层源码 |
| [Haven](https://glasshaven.github.io/Haven/gpu-acceleration.html) | R1–R8 逐层根因分析 | AHB 分配器思路、vtest coherency |
| [zenithblue-oss/panvk-kbase-android](https://github.com/zenithblue-oss/panvk-kbase-android) | PanVK on kbase（v6–v14） | 直接使用其 release |
| [BkaNeko/mali-r54-port](https://github.com/BkaNeko/mali-r54-port) | xaga 的 Mali r32p1→r54p1 | 备选路线（可能原生有 maintenance5） |

**我们独有的部分**：把上面这些拼成「Android 原生 QEMU + KVM + venus」这一条链。截至 2026-12-07，公开实现里没搜到同样的组合。

**但这话的边界要说清**：
- 不是「首个 Mali + Venus」（DroidHost / Haven / DavidCimo 都做过）
- 不是「首个 Android 上跑 QEMU」（QEMUCompanion / Limbo / Vectras 都做过）
- 不是「首个手机跑 KVM」（很多人做过）
- **是**「把这三者拼在一起，并为它解决了 bionic 静态链接 venus 的问题」——而这个还没联合验证

---

## 自己踩出来、上游文档里没有的坑

这几条是可以回报上游的：

1. **兼容层必须编 glibc 版给 guest**
   bionic 版依赖 `libdl.so`，guest 只有 `libdl.so.2`。加载器报错后**静默跳过层**，应用层完全看不出问题（特性还是 false）。必须 `VK_LOADER_DEBUG=layer,error` 才看得到。DroidHost 的 README 里没写这条。

2. **apiVersion 1.1 的真实成因**
   `src/virtio/vulkan/vn_instance.h` 的 `VN_MAX_API_VERSION` 按 `ANDROID_STRICT` + `ANDROID_API_LEVEL` 分支。Ubuntu 官方包走最低那支。`MESA_VK_VERSION_OVERRIDE=1.4` 可绕过（它在 `vn_physical_device_sanitize_properties` 里优先于整个 cap 逻辑）。

3. **QEMU 链接 virglrenderer 要补三个符号**
   `timespec_get`（API<29 缺）、`property_get`（libcutils）、`AHardwareBuffer_*`（要 `-landroid`）。

4. **QEMUCompanion 脚本的四个隐藏问题**
   `PKG_CONFIG_LIBDIR` 硬覆盖、裸 `nm` 在 NDK PATH 下失败、CMake 4.x 拒老 `cmake_minimum_required`、ftp.gnu.org 不可达（清华镜像返回 15KB 错误页，要用阿里云）。

5. **venus 必须关 fence feedback**
   `VN_PERF=no_fence_feedback`。不设不是慢，是**永久卡住**（实测超时 5 分钟）。

---

## 目录

```
gpu/
├── STATUS.md              本文件
├── README.md              两条路线总览
├── mali-compat/           Mali 兼容层（manifest + 说明）
├── icd/                   ICD 描述
├── patches/               三份必打补丁 + AHB 分配器脚本
├── build/                 四个构建脚本
└── scripts/               探测、闸门、启动、测试脚本
docs/
├── 09-tcg-x64-vmvga.md    路线 A
└── 10-kvm-arm64-venus.md  路线 B
```
