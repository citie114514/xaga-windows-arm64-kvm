# Mali 兼容层（xaga 移植）

把 Mali-G610 缺、DXVK 要的 Vulkan 特性在中间模拟出来。

## 出处

移植自 [DroidHost `tools/venus/layer`](https://github.com/linuszz/DroidHost)（3972 行，7 个文件）。
原作者已在 Mali-G715（Pixel 9 Pro）上逐项验证。

**本目录只放 manifest 与说明，源码与构建产物不入库**——用 `gpu/build/build-mali-compat.sh` 重编。

## 改了什么

| 项 | 上游 | 本移植 |
|---|---|---|
| 层名 | `VK_LAYER_DROIDHOST_mali_compat` | `VK_LAYER_XAGA_mali_compat` |
| 环境变量 | `DROIDHOST_MALI_COMPAT` | `XAGA_MALI_COMPAT` |
| 默认行为 | 只在 `WINEPREFIX` 存在时开（Steam 场景） | **默认开**（venus guest 不经过 Wine） |
| 进程名判断 | glibc 的 `program_invocation_short_name` | `/proc/self/comm`（bionic 没有前者） |
| BC 解码库 | 需自备 `bcdec.h` | 从 [iOrange/bcdec](https://github.com/iOrange/bcdec) 取 |

## 实测结果（xaga / Android 15 / Mali-G610 / venus）

```
                     无层      有层
fillModeNonSolid     false  →  true
multiViewport        false  →  true
dualSrcBlend         false  →  true
textureCompressionBC false  →  true
shaderClipDistance   false  →  true
shaderCullDistance   false  →  true
VK_EXT_robustness2   MISSING→  present
VK_KHR_maintenance5  MISSING   MISSING  ← 层不处理这个
```

## ⚠️ 必须编成 glibc 版

这是踩过的坑，记下来省事：

- **bionic 版**（NDK 编）依赖 `libdl.so`。guest 是 glibc，只有 `libdl.so.2`。
- 加载器会报 `libdl.so: cannot open shared object file` 然后**静默跳过这个层**——应用层完全看不出问题，只是特性还是 false。
- 用 `VK_LOADER_DEBUG=layer,error` 才能看到这行。

所以 guest 侧必须用 `aarch64-linux-gnu-gcc` 编（`gpu/build/build-mali-compat.sh` 会两个都编）。

## DXVK 版本对应关系

查 [DXVK 官方 wiki](https://github.com/doitsujin/dxvk/wiki/Driver-support)：

| DXVK | 要求 | 在 xaga + venus 上 |
|---|---|---|
| 3.x | Vulkan 1.4 + `maintenance5` + `maintenance6` + `load_store_op_none` + `robustness2` + `transform_feedback` + `depth_clip_enable` | ❌ 缺太多 |
| 2.7 | Vulkan 1.3 + `VK_KHR_maintenance5` | ❌ maintenance5 缺失，层不模拟 |
| **1.10.3** | **Vulkan 1.1** | ✅ **兼容层已覆盖它的全部要求** |

**结论：当前唯一可跑的是 DXVK 1.10.3。** 要上 2.7+ 有两条路：
1. 给兼容层加 `VK_KHR_maintenance5` 的模拟（它是纯 API 便利扩展，理论上可空实现转发）
2. 升 Mali 驱动到 r54p1（BkaNeko/mali-r54-port），可能原生就有

## 启用

```bash
# 默认开
export XAGA_MALI_COMPAT=1

# 关
export XAGA_MALI_COMPAT=0

# 调试：看应用在创建设备前问了什么
export XAGA_MALI_COMPAT_TRACE=1

# 看层是否被加载器接受
export VK_LOADER_DEBUG=layer,error
```

## 许可

源码来自 DroidHost，遵循其原始许可（层代码为 MIT，其余部分见上游）。
本目录的 manifest 与说明文字沿用本仓库 MIT。
