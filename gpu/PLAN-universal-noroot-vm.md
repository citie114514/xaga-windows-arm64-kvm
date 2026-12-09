# 方案（修正）：无 root 通用虚拟机 + Mali GPU 加速

> 2026-12-09。目标从「KVM 高性能」改为「普惠：无 root、通用机型、TCG + Mali GPU」。

---

## 目标

做一个 **Winlator 式的通用虚拟机 App**：

- **无 root**，装 APK 就能用
- **不绑定机型**，所有 Mali GPU 手机都能跑
- **TCG 软件模拟 CPU**（KVM 在 MTK 上是少数机型，不做依赖）
- **Mali GPU 真加速**（不是 llvmpipe 软渲染）

---

## 最重要的发现：Haven 已经把墙全撞过一遍了

[Haven](https://github.com/GlassHaven/Haven) 是一个 Android 上的 Linux 容器应用，
它的 [GPU 加速工程记录](https://glasshaven.github.io/Haven/gpu-acceleration.html)
（R1–R8）在 **Pixel 8 Pro / Mali-G715 / 无 root / proot 笼子** 里
把 venus 的每一个坑都踩了并给出了解法。

**关键是：我们撞的是同一批墙。**

### 对照表

| 我们遇到的 | Haven 的记录 | 解法 |
|---|---|---|
| `/dev/mali0` 需要 root | "render node is denied to the app uid" | **用系统 libvulkan/EGL**，不自己开设备节点 |
| `minigbm_allocation is not enabled` | R1 同一句报错 | **AHB 分配器**（我们的 0001 就是这个） |
| `stuck in fence wait` 挂死 | R1 Layer 1 | **`VN_PERF=no_fence_feedback`**（我们已用） |
| **`pthread_mutex_lock called on a destroyed mutex`** | **R1 Layer 2，已定位到上游 bug** | **`vkr_device_destroy()` 里 mutex 销毁顺序错了** |
| `dma_buf_size 0 < blob_size` | — | 见下方说明 |
| guest 侧内存不一致 / 花屏 | R5–R7，`vtest_bo_flush` 是空函数 | **submit 前 `dc cvac` 刷 cache** |

### 那个 FORTIFY 崩溃是**上游真 bug**，有明确修法

Haven 的记录（R1 Layer 2）：

> `vkr_device_destroy()` (`src/venus/vkr_device.c`) destroys `dev->object_mutex`
> **before** the object-cleanup loop that locks it (`vkr_device_remove_object`),
> so a device torn down "with valid objects" locks a destroyed mutex —
> UB-but-silent on glibc, **fatal under Android bionic FORTIFY**.
> **Fix = destroy the mutex after the cleanup loop** (one hunk).
> Present in upstream main `b7255563`, introduced by `7d81b255`.

**这就是我们 vkmark 崩溃时看到的那句 FORTIFY。** 一个 hunk 就能修。

### 内存一致性：R7 的解法

> venus 的 vtest renderer 把 app 内存 `mmap(MAP_SHARED)` 成 host3d dma-buf
> 并声明 `HOST_COHERENT`，但 `vtest_bo_flush`/`vtest_bo_invalidate` 是**空函数**
> （代码注释自己写着 "we know vtest can lie"）。
> ARM 上 guest CPU 的缓存写不会在 Mali 读之前写回 dma-buf。
>
> **修法**（`vn_renderer_vtest.c`）：跟踪已映射的 host-visible bo，
> 每次 vtest submit 前 `dc cvac`（clean to Point-of-Coherency）刷它们的范围。
> 实测：jellyfish 从 5/24 帧有内容 → **24/24 全帧正确**。

---

## 技术路线的关键转变

### ❌ 原来的做法：自带 PanVK

```
QEMU → virglrenderer → PanVK（我们编的）→ /dev/mali0
```

**问题**：需要访问 `/dev/mali0`，无 root 下 SELinux 会拦；而且 PanVK 版本要跟机型匹配。

### ✅ 正确做法：用系统自带的 Vulkan 驱动

```
QEMU → virglrenderer → 系统 libvulkan.so（厂商 Mali 驱动）→ Mali
```

**好处**：
- 普通 App 本来就能用 Vulkan，**不需要任何特殊权限**
- 厂商驱动是最优版本，性能最好
- 不用为每个机型编译 PanVK
- 这就是 Haven 和 Termux 社区验证过的路子

参考 [thatmg393/vulkan-virtio-venus-termux](https://github.com/thatmg393/vulkan-virtio-venus-termux)：

```bash
LD_PRELOAD=/system/lib64/libvulkan.so virgl_test_server --no-virgl --venus
```

`LD_PRELOAD` 系统 libvulkan 即可，无 root。

### Mesa 官方对 host 驱动的要求（我们的场景正好满足）

[Venus 文档](https://docs.mesa3d.org/drivers/venus.html)列出：

- Android 平台需要：Vulkan 1.1 + `VK_EXT_external_memory_dma_buf`
  + `VK_EXT_image_drm_format_modifier` + `VK_EXT_queue_family_foreign`
- **已测试通过的驱动列表里有 "ARM Mali (Proprietary) r32p0 or later"**

**Mali 厂商驱动就在官方支持列表里。** 这条路线是被 Mesa 官方验证的。

---

## 需要做的补丁清单

| 编号 | 内容 | 来源 | 状态 |
|---|---|---|---|
| 0001 | AHB 分配器 | 我们自己写的 | ✅ 已有 |
| 0002 | QEMU Android EGL | 我们 | ✅ 已有 |
| 0004/0005/0006 | venus-only 三项 | 我们 | ✅ 已有 |
| 0009 | QEMU fence 立即完成（2D） | 我们 | ✅ 已有 |
| **0014** | **`vkr_device.c` mutex 销毁顺序** | Haven R2 | ⏳ 要加 |
| **0015** | **`vn_renderer_vtest.c` 提交前 `dc cvac`** | Haven R7 | ⏳ 要加 |
| — | `VN_PERF=no_fence_feedback` | 环境变量 | ✅ 已用 |

0014 / 0015 都是 Haven 验证过的具体修法，直接照做。

---

## 关于 dma_buf_size 0

我们之前遇到的 `mem dma_buf_size 0 < blob_size`，在 Haven 的方案里
AHB 是走 `getNativeHandle` → dup fd → `VkImportMemoryFdInfoKHR{DMA_BUF_BIT_EXT}`。

AHB 导出的 fd 对 `lseek` 返回 0 是正常的。Haven 的代码路径里
`valid_fd_types` 应该标成 **OPAQUE** 而不是 DMABUF，或者干脆不做尺寸检查。

我们的 0010/0011 两个补丁方向是对的，只是当时用 PanVK 才暴露。
换成系统 Mali 驱动后行为可能不同，**要重新验证**。

---

## 实施步骤

### 第 1 步：先验证「系统 libvulkan + venus」在 xaga 上能通

不需要 QEMU，不需要 guest。就在 Android 上：

```bash
# 起 venus server，用系统 Vulkan
LD_PRELOAD=/system/lib64/libvulkan.so \
  virgl_test_server --no-virgl --venus --socket-path=/data/local/tmp/vt.sock

# 另开一个 shell，用 guest 侧的 venus ICD 连它
VK_DRIVER_FILES=<virtio_icd.json> \
VN_DEBUG=vtest \
VTEST_SOCKET=/data/local/tmp/vt.sock \
vulkaninfo --summary
```

如果这里能看到 `Virtio-GPU Venus (Mali-G610)`，
**说明无 root 路线在 xaga 上成立**，后面就有底气。

注意：这一步**不需要 root**，普通 shell 就行（virgl_test_server 是普通进程）。

### 第 2 步：把补丁打全

在 virglrenderer 上加 0014（mutex）和 0015（coherency），
重新交叉编译，确保能跑在普通 app 沙箱里。

### 第 3 步：QEMU 接上

我们的 QEMU 已经能用 venus（补丁都在），
只需把 host 侧从 PanVK 换成系统 libvulkan：

- 编译 virglrenderer 时 `-Dvulkan-dload=true`
- 运行时确保能 dlopen 系统 libvulkan
- 不设 `VK_ICD_FILENAMES`，让它用系统默认 ICD

### 第 4 步：TCG 调优

搬 AtlasVM 的参数：

```
-accel tcg,thread=multi,split-wx=off,tb-size=256
```

外加 `-drive ...,cache=unsafe`。

### 第 5 步：App 打包

- QEMU + virglrenderer + 依赖打进 APK
- 显示用 egl-headless + 自绘（或参考 AtlasVM 的 dbus 方案）
- 镜像管理 UI

---

## 与 Winlator Mali 版的区别

| | Winlator Mali | 我们 |
|---|---|---|
| 架构 | Wine + Box64（**容器**，不是虚拟机） | QEMU TCG（**真虚拟机**） |
| 能跑 | Windows 应用（x86 翻译） | 完整 Windows / Linux 系统 |
| GPU | virgl（GL 2.1 上限）或 Vulkan 包装 | **venus（Vulkan 1.1+，无 2.1 上限）** |
| 内核 | 不需要 | 不需要（TCG 全用户态） |

**venus 相比 virgl 的关键优势**：virgl 走 GLES，桌面 GL 卡在 2.1；
venus 直接透传 Vulkan，能上 Vulkan 1.1+，配合 zink 可以到 GL 3.2+。

---

## 风险

| 风险 | 说明 |
|---|---|
| 系统 Mali 驱动版本 | 太老的驱动可能缺 `VK_EXT_image_drm_format_modifier` |
| venus coherency | 0015 是 Haven 在 Mali-G715 上验证的，G610 要重测 |
| TCG 性能 | Windows 启动会很慢，实用价值取决于目标应用 |
| 显示合成 | Android EGL 没有 `EGL_EXT_image_dma_buf_import`，只能 CPU copy |

---

## 下一步

**先做第 1 步**（系统 libvulkan + venus 的独立验证）。
不需要 QEMU、不需要 guest、不需要 root，十分钟能出结果。

设备恢复后我第一件事就做这个 —— 它直接决定整条路线成不成立。
