# 关键发现：virtio-gpu 是模块，不在 boot.img 里

> 2026-12-11。这条发现改变了整个内核方案的思路。

---

## 1. 发现

在 `Kernel-Pandora-5.10-26w08d-120358.zip` 的 `Image`（39.3 MB 内核本体）里统计字符串：

| 字符串 | 出现次数 | 含义 |
|---|---|---|
| `virtio` | 73 | virtio 核心存在 |
| `virtio_ring` | 1 | 环形队列核心 |
| `virtio_pci` | **0** | ❌ 不在内核里 |
| `virtio_blk` | **0** | ❌ 不在内核里 |
| `virtio_net` | **0** | ❌ 不在内核里 |
| `virtio_mmio` | **0** | ❌ 不在内核里 |
| `virtio_gpu` | **0** | ❌ 不在内核里 |
| `virtgpu` | **0** | ❌ 不在内核里 |
| `shmem_read_mapping_page` | 1 | 在导出符号表里 |

`virtio` 的 73 次出现全部来自核心与无关子系统：

```
drivers/virtio/virtio.c
drivers/virtio/virtio_ring.c
fs/fuse/virtio_fs.c                    ← virtiofs（容器用）
drivers/remoteproc/remoteproc_virtio.c ← MTK 远程处理器
net/vmw_vsock/virtio_transport_common.c
```

**没有任何 `virtio_pci` / `virtio_gpu` 的痕迹。**

---

## 2. 结论

**virtio-gpu 驱动是以模块（`.ko`）形式加载的，不在 boot.img 的内核镜像里。**

这解释了三件此前想不通的事：

### 2.1 为什么内嵌配置说 `# CONFIG_DRM_VIRTIO_GPU is not set`

那份配置（GKI 5.10.101 基线）确实是**内核本体**的配置 ——
内核本体里 virtio-gpu 就是关的。

但设备上 venus 能跑，是因为运行时从
`/vendor/lib/modules/` 加载了 `virtio_gpu.ko`（或类似名字）。

**所以「内嵌配置说没 virtio-gpu」和「设备有 venus」并不矛盾。**

### 2.2 为什么 `hostmem` 从 256M 改到 1G 完全没用

之前以为是「hostmem 那条路没被用到」。现在有了更准确的解释：
virtio-gpu 是模块，模块的加载参数与内核内建参数是两套东西。

### 2.3 `CONFIG_UDMABUF` 到底该改哪个配置

**这是最关键的推论：**

`udmabuf` 是 `drivers/dma-buf/udmabuf.c`，与 virtio-gpu 同级。
如果 virtio-gpu 是模块，那 **udmabuf 也很可能是模块**，
或者至少可以编译成模块。

但之前从内嵌配置读到 `CONFIG_MODVERSIONS=y`，
这条约束对**所有模块**都生效 —— 包括厂商已经编译好的那些 `.ko`。

---

## 3. 立刻可做的一件事：查设备上的模块

设备连上后，这条命令能一次性回答很多问题：

```sh
adb shell su -c 'ls -la /vendor/lib/modules/ | grep -iE "virtio|udmabuf|dma"'
```

期望看到：

```
virtio_pci.ko
virtio_gpu.ko        ← 或 virtio-gpu.ko / drm_virtio_gpu.ko
virtio_blk.ko
virtio_net.ko
virtio_ring.ko
virtio.ko
virtio_mmio.ko
```

如果 `udmabuf.ko` 已经在列表里，那问题就变成「为什么没加载」，
而不是「需要编译」。

```sh
# 查已加载的模块
adb shell su -c 'lsmod | grep -iE "virtio|udmabuf"'

# 查模块信息（vermagic）
adb shell su -c 'modinfo /vendor/lib/modules/virtio_gpu.ko 2>/dev/null | head -10'
```

`modinfo` 会输出 `vermagic=`，那是模块能加载所需的版本串。
**如果厂商的 `.ko` 能加载，说明我们有办法产出能加载的 `.ko`。**

---

## 4. 对 CONFIG_UDMABUF 方案的影响

### 4.1 好消息

如果 virtio-gpu 是模块，说明：

1. 内核本体（boot.img）**不需要重编** —— 只需加一个模块
2. `MODVERSIONS` 的约束虽然存在，但厂商的模块已经通过了这个约束，
   说明这套构建体系是自洽的
3. 只要能用**同一套构建环境**编出 `udmabuf.ko`，就能加载

### 4.2 坏消息

`MODVERSIONS=y` 意味着符号 CRC 必须匹配。
厂商的 `.ko` 里有 CRC，我们可以**从现有模块反推**需要哪些符号的 CRC ——
但 `udmabuf` 用到的符号（`shmem_read_mapping_page`、`dma_buf_export` 等）
不一定被现有模块引用过。

### 4.3 一个可能绕开 MODVERSIONS 的思路

Linux 支持 `CONFIG_MODULE_FORCE_LOAD` / `--force` 加载模块，
绕过 vermagic 检查（但**不能**绕过 CRC 检查，除非内核编译时就没开 MODVERSIONS）。

现代内核通常不允许 `--force` 跳过 CRC。

**所以还是需要同版本的 `Module.symvers`。**

---

## 5. 下一步优先级

| 优先级 | 动作 | 依赖 |
|---|---|---|
| 1 | 查 `/vendor/lib/modules/` 有没有 `udmabuf.ko` | 设备在线 |
| 2 | 查 virtio 模块的 `modinfo`（vermagic） | 设备在线 |
| 3 | 找 Pandora 源码或 `Module.symvers` | 需要用户提供 |
| 4 | 若无源码，考虑用现有 `.ko` 反推符号表 | 技术难度高 |

**第 1 条最重要** —— 如果 `udmabuf.ko` 已经存在，整个问题就解决了。
