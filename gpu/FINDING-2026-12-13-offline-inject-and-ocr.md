# Windows ARM64 来宾驱动来源核对

日期：2026-12-13　设备：xagapro / MT6895 / Android 15

---

## 1. 驱动来源核对（结论：可用，但 3D 要另找）

### virtio-win ISO

```
卷标        : virtio-win-0.1.302
DriverVer   : 07/22/2026, 100.103.104.30200
```

`w11/ARM64/` 下 **12 个驱动齐全**：

```
Balloon  NetKVM  pvpanic  viofs  viogpudo  vioinput
viomem   viorng  vioscsi  vioserial  viosock  viostor
```

**无 ARM64X 目录**，但各驱动文件本身是纯 ARM64（`viostor.sys` PE machine = 0xaa64）。

**关键限制**：`viogpudo` 是 Display-Only Driver，**只有 2D 显示，没有 3D**。

### viogpu3d（utmapp/viogpu-wddm v0.6）

```
DriverVer        : 11/17/2026, 100.6.101.58000
INF 段           : [RHEL.NTARM64.10.0...16299]      ← 原生 ARM64
硬件 ID          : PCI\VEN_1AF4&DEV_1050&SUBSYS_11001AF4&REV_01
Class            : Display
viogpu3d.sys     : ARM64（PE machine 0xaa64 实测）
```

含 3D 组件：

```
neptune_umd_arm64.dll      Neptune D3D UMD
vulkan_virtio_arm64.dll    Venus Vulkan ICD
virtio_icd.json            api_version 1.4.340, library_path .\vulkan_virtio.dll
```

INF 里注册：`HKR,, VulkanDriverName, %REG_SZ%, %13%\virtio_icd.json`

**注意**：`viogpudo` 与 `viogpu3d` 硬件 ID **相同**（都是 DEV_1050）。
viogpu3d 的 DriverVer 更新，会胜出。若只想 2D，应只放 viogpudo。

---
