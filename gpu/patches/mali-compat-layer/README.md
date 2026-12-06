# Mali 兼容层（路线 A 必需）

DXVK 在 Mali 上会因缺若干 Vulkan 特性**直接拒绝设备**。这层 Vulkan implicit layer 在中间补上这些特性，让 DXVK 认为 GPU 合格。

## 出处

移植自 [DroidHost `tools/venus/layer`](https://github.com/linuszz/DroidHost)，作者已在 Pixel 9 Pro（Mali-G715）上逐项验证。

原始文件：
- `layer.c` —— loader 管道、特性/限制上报、device 创建、hook 表
- `pipeline.c` —— pipeline、shader module、viewport
- `spirv.c` —— SPIR-V 改写（clip/cull distance、第二混合源）
- `bc.c` —— BC 格式、image、上传
- `VkLayer_droiddeck_mali_compat.json` —— implicit layer manifest

## 要补的特性

DXVK 3.1.1 拒绝 Mali 的原因（`dxvk/dxvk_device_info.cpp` 的 `getFeatureList`）：

| 特性 | 处理方式 | 复杂度 |
|---|---|---|
| `fillModeNonSolid` | LINE / POINT 多边形按 FILL 画 | 低 |
| `multiViewport` | 报 `maxViewports=16`，pipeline 与 `vkCmdSetViewport[WithCount]` 只保留第一个 | 低 |
| `robustBufferAccess2` | 降级报 `robustBufferAccess`（v1） | 低 |
| `shaderClipDistance` | 逐 pipeline 模拟：末级预光栅阶段把距离写进空闲 varying，片元着色器读回，任一为负则 `OpKill`。**仅当该阶段是唯一使用距离的阶段且片元着色器代码已知**时才做，否则丢弃 | 高 |
| `shaderCullDistance` | 直接丢弃 | 低 |
| `dualSrcBlend` | 报 `maxFragmentDualSrcAttachments=1`。`Index 1` 的片元输出改 Private；`SRC1_*` 混合因子映射到 source alpha | 中 |
| `textureCompressionBC` | BC1–BC7 按 RGBA8/R8/RG8/RGBA16F 创建，上传时 CPU 用 `bcdec` 解码 | **先关** |

## xaga 上的取舍

**第一版只补前 6 项，`textureCompressionBC` 先关。**

理由：BC 的 CPU 解码让资源加载极慢（DroidHost 实测会话内存只剩 1–2 GB，BC 纹理解放后膨胀 4–8 倍）。xaga 8GB 版勉强，6GB 版不该开。先求「能跑起来看到画面」，再谈贴图正确性。

如果 DXVK 因为缺 BC 而拒绝启动，则把 `textureCompressionBC` 也打开——此时接受加载慢，但至少能验证链路。

## 启用方式

```bash
export VK_LOADER_LAYERS_ENABLE=VK_LAYER_droiddeck_mali_compat
# 或强制开（调试用）
export DROIDHOST_MALI_COMPAT=1
# 禁用
export DROIDHOST_MALI_COMPAT=0
```

## 待做

- [ ] 从 DroidHost 拉取四个源文件
- [ ] 改 manifest 名字（去掉 droiddeck 前缀，避免和已装应用冲突）
- [ ] 去掉 DroidHost 特有的判断（`WINEPREFIX` 检查、gamescope 相关）
- [ ] 加 NDK 编译脚本
- [ ] 在 xaga 上验证：`vulkaninfo` 经这层后能报出 DXVK 要的 7 个特性
