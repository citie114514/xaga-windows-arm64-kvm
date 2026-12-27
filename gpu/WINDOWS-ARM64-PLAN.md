# Windows ARM64 来宾图形驱动

## 1. Windows 侧 GPU 通路：viogpu3d（本轮最重要发现）

之前判断「Windows guest 没有 virtio-gpu 驱动，GPU 加速无从谈起」——**这个判断是错的**。

[`utmapp/viogpu-wddm`](https://github.com/utmapp/viogpu-wddm) **v0.6（2026-11-17 发布）** 提供了
**已签名**的 ARM64X 驱动包，其中 `viogpu3d` 是完整 WDDM 驱动，它的 INF 直接注册：

- **Neptune UMD**（`neptune_umd.dll`）作为 Direct3D 用户态驱动
- **Venus Vulkan ICD**（`virtio_icd.json` → `vulkan_virtio.dll`）作为 Vulkan 驱动

> 原话（README）：「**`viogpu3d`** is a full WDDM driver with 3D acceleration. Its INF registers
> the **Neptune** user-mode driver (`neptune_umd.dll`, Mesa's Direct3D over virtio) as the
> Direct3D UMD, and the **Venus Vulkan ICD** (`virtio_icd.json` → `vulkan_virtio.dll`) as the
> Vulkan driver.」

v0.6 的 release note 还明确写着：

> **Vulkan (Venus) works out of the box:** with the driver installed, Vulkan apps now find the
> "Virtio-GPU Venus" device without any `VK_DRIVER_FILES` override.
> **x64 Vulkan apps on Windows on Arm:** the Vulkan driver is now packaged as ARM64X, so
> x64-emulated and ARM64EC Vulkan games and apps (most Steam games, including Quake II RTX)
> can use Venus, not only native ARM64 apps.

**这打通了 Windows 侧整条链路**：

```
D3D9/10/11 应用
   ↓ DXVK（d3d9.dll / d3d11.dll 旁置）
Vulkan
   ↓ vulkan_virtio.dll（Venus ICD，ARM64X，支持 x64 模拟）
virtio-gpu（QEMU venus=on）
   ↓
宿主 Mali-G610 Vulkan
```

不需要自建 VS2022 + WDK——**直接用官方签名包**。

### 已下载并核对的驱动资产

| 文件 | 大小 | 说明 |
|---|---|---|
| `viogpu3d-arm64x-signed.zip` | 2,784,710 B | **主驱动包**（ARM64X，含 Venus ICD） |
| `viogpudo-arm64-signed.zip` | 267,581 B | 纯显示驱动（无 3D，备选） |

`viogpu3d-arm64x-signed.zip` 解包内容（实测）：

```
drivers/viogpu3d/viogpu3d.sys            225 KB   内核驱动（已签名）
drivers/viogpu3d/viogpu3d.inf              4 KB
drivers/viogpu3d/viogpu3d.cat             16 KB
drivers/viogpu3d/vulkan_virtio.dll       240 KB   Venus ICD 前置（ARM64X）
drivers/viogpu3d/vulkan_virtio_arm64.dll 1687 KB  arm64 视图
drivers/viogpu3d/vulkan_virtio_ec.dll    1498 KB  arm64ec 视图（跑 x64 应用）
drivers/viogpu3d/virtio_icd.json           <1 KB  ICD 清单
drivers/viogpu3d/neptune_umd.dll          35 KB   D3D UMD 前置（ARM64X）
drivers/viogpu3d/neptune_umd_arm64.dll  1314 KB
drivers/viogpu3d/neptune_umd_ec.dll     1353 KB
drivers/viogpu3d/neptune_umd_x86.dll    1175 KB   32 位（WOW64）
drivers/viogpu3d/vgpusrv.exe             202 KB   分辨率服务
drivers/viogpu3d/viogpuap.exe            201 KB   分辨率代理
```
