# DXVK 的硬性要求 vs Mali-G610 的实际能力

> 2026-12-11。从 **DXVK 源码**提取的权威清单，不是二手资料。
> 源：`src/dxvk/dxvk_device_info.cpp` 的 `getFeatureList()`（master 分支）。

---

## 1. 提取方法

DXVK 用宏定义特性表，第三个参数 `true` 表示**硬性要求**：

```cpp
#define ENABLE_FEATURE(version, name, require) \
   FeatureEntry { nullptr, nullptr, \
      &m_featuresSupported.version.name, \
      &m_featuresEnabled.version.name, \
      require, #name }

ENABLE_FEATURE(core.features, dualSrcBlend, true),    // ← true = 必需
ENABLE_FEATURE(core.features, depthBounds,  false),   // ← false = 可选
```

按 `, true)` 过滤，得到 **53 项硬性要求**。

---

## 2. 完整清单（53 项）

### 2.1 Vulkan 1.0 核心特性（22 项）

| 特性 | Mali-G610 | 备注 |
|---|---|---|
| `depthBiasClamp` | ? | 待实测 |
| `depthClamp` | ? | 待实测 |
| **`dualSrcBlend`** | ✅ 有 | 实测 `dualSrcBlend=1` |
| **`fillModeNonSolid`** | ✅ 有 | 实测 `fillModeNonSolid=1` |
| `fragmentStoresAndAtomics` | ? | 待实测 |
| `fullDrawIndexUint32` | ? | 待实测 |
| `geometryShader` | ✅ 有 | 实测 `geometryShader=1` |
| `imageCubeArray` | ? | 待实测 |
| `independentBlend` | ? | 待实测 |
| `multiDrawIndirect` | ? | 待实测 |
| **`multiViewport`** | ✅ 有 | 实测 `multiViewport=1` |
| `occlusionQueryPrecise` | ? | 待实测 |
| `robustBufferAccess` | ✅ 有 | 实测 `robustBufferAccess=1` |
| `sampleRateShading` | ? | 待实测 |
| `samplerAnisotropy` | ? | 待实测 |
| **`shaderClipDistance`** | ✅ 有 | 实测 `shaderClipDistance=1` |
| **`shaderCullDistance`** | ✅ 有 | 实测 `shaderCullDistance=1` |
| `shaderImageGatherExtended` | ? | 待实测 |
| `shaderInt16` | ? | 待实测 |
| `shaderInt64` | ? | 待实测 |
| `shaderSampledImageArrayDynamicIndexing` | ? | 待实测 |
| **`textureCompressionBC`** | ✅ 有 | 实测 `textureCompressionBC=1` |

**7 项已确认具备**（加粗），其余待实测。

> ⚠️ **重要**：这 7 项之前被误判为「Mali 缺失」。
> 实际是我们早期的探针有 bug（`VkPhysicalDeviceProperties` 只声明 6 个字段，
> 驱动写越界导致读数全错）。用 2048 字节尾缓冲重测后，
> **Mali-G610 是 Vulkan 1.4.363，这 7 项全部具备**。
> 详见 [`FINDING-venus-mali-import-fix.md`](FINDING-venus-mali-import-fix.md) §2。

### 2.2 Vulkan 1.1 特性（2 项）

| 特性 | Mali-G610 |
|---|---|
| `shaderDrawParameters` | ? |
| `storageBuffer16BitAccess` | ? |

### 2.3 Vulkan 1.2 特性（16 项）

| 特性 | Mali-G610 |
|---|---|
| `bufferDeviceAddress` | ? |
| `descriptorIndexing` | ? |
| `storageBuffer8BitAccess` | ? |
| `descriptorBindingSampledImageUpdateAfterBind` | ? |
| `descriptorBindingUpdateUnusedWhilePending` | ? |
| `descriptorBindingPartiallyBound` | ? |
| `hostQueryReset` | ? |
| `runtimeDescriptorArray` | ? |
| `samplerMirrorClampToEdge` | ? |
| `scalarBlockLayout` | ? |
| `shaderInt8` | ? |
| `timelineSemaphore` | ? |
| `uniformBufferStandardLayout` | ? |
| `vulkanMemoryModel` | ? |

### 2.4 Vulkan 1.3 特性（8 项）

| 特性 | Mali-G610 |
|---|---|
| `inlineUniformBlock` | ? |
| `computeFullSubgroups` | ? |
| `dynamicRendering` | ? |
| `maintenance4` | ? |
| `shaderDemoteToHelperInvocation` | ? |
| `shaderZeroInitializeWorkgroupMemory` | ? |
| `subgroupSizeControl` | ? |
| `synchronization2` | ? |

### 2.5 扩展（5 项）

| 扩展 | Mali-G610 |
|---|---|
| `VK_EXT_depth_clip_enable` | ? |
| **`VK_EXT_robustness2`**（`robustBufferAccess2` + `nullDescriptor`） | ? |
| **`VK_KHR_load_store_op_none`** | ? |
| **`VK_KHR_maintenance5`** | ? |
| **`VK_KHR_maintenance6`** | ? |
| `VK_KHR_swapchain` | ? |

---

## 3. 关键结论：DXVK 版本选择

| DXVK 版本 | Vulkan 要求 | 可行性 |
|---|---|---|
| **3.x**（master） | 上面 53 项全要 | ❌ 要求过高，几乎不可能 |
| **2.7** | Vulkan 1.3 + `maintenance5` | ⚠️ 需要 `maintenance5` |
| **1.10.3** | **Vulkan 1.1** | ✅ **最现实** |

### 为什么 1.10.3 最现实

Vulkan 1.1 只要求 2.1 那两项额外特性，
加上 1.0 核心的 22 项 —— **而我们已经确认 Mali-G610 有 7 项关键的**，
且它是 Vulkan **1.4.363**（远超 1.1）。

剩下待实测的项大概率也有（Mali 驱动通常完整实现 1.0/1.1 核心特性）。

### 2.x 需要什么

从 DXVK 2.7 开始要求 `VK_KHR_maintenance5`。
这是**纯 API 便利扩展**（提供 `vkCmdBindIndexBuffer2` 等），理论上可以：
- 空实现 + 转发到旧接口
- 或者升 Mali 驱动到 r54p1（`BkaNeko/mali-r54-port`），可能原生支持

---

## 4. 下一步：把「?」全部变成确定值

需要一份**完整的 Vulkan 特性清单**。两种方式：

### 方式 A：`vulkaninfo` 完整输出（推荐）

```sh
# guest 内
sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
         VN_PERF=no_fence_feedback \
         vulkaninfo > /tmp/vkfull.txt 2>&1

# 提取所有特性
grep -E "^\s+\w+ = " /tmp/vkfull.txt
```

### 方式 B：写个专门的探针

我们已经有了 `gpu/releases/dmabuf_import_test.c`，
可以扩展它输出全部 53 项。

**建议用方式 A** —— `vulkaninfo` 的输出是标准格式，不容易漏。

---

## 5. 这份清单的价值

1. **不再依赖二手资料**。DroidDeck 文档说 Mali 缺 7 项，但那是 Mali-G715/G925 的实测；
   G610 的实际能力必须自己测。
2. **明确了 DXVK 版本选择**。1.10.3 是当前唯一现实选项。
3. **给出了可执行的验证路径**。跑一次 `vulkaninfo` 就能把 53 项全部确定。

---

## 6. 待办

- [ ] 设备连上后跑 `vulkaninfo` 完整输出
- [ ] 把 53 项逐个填进上面的表
- [ ] 确认 DXVK 1.10.3 的全部要求是否满足
- [ ] 若满足 → 直接上 DXVK 1.10.3，不需要兼容层
- [ ] 若不满足 → 只对缺的那几项做兼容层（而不是照搬 DroidDeck 的 7 项）
