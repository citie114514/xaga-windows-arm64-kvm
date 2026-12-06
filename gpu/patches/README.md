# patches/

三份必打补丁，全部有出处。**每份都是别人写的**，这里只做归档、说明「不打会怎样」、以及适配到 xaga 的注记。

---

## 0001 · virglrenderer AHB 分配器

**解决**：Android 上没有 `/dev/dri`，virglrenderer 的 venus renderer 只能通过 minigbm 分配可导出的设备内存，而 minigbm 依赖 render node。

**症状**（不打）：
```
vkr: minigbm_allocation is not enabled
vkBindBufferMemory2 CS error
FORTIFY abort
```

**做法**：加一条 `ENABLE_AHB_ALLOCATION` 分支 —— 用 `AHardwareBuffer` 分配，`getNativeHandle` 拿 fd 并 dup，再 `VkImportMemoryFdInfoKHR{DMA_BUF_BIT_EXT}` 导回 Vulkan。

**出处**：[Haven `gpu-acceleration.html`](https://glasshaven.github.io/Haven/gpu-acceleration.html)（"Allocation wall — found and cleared" 一节）

**xaga 注记**：本机实测 Mali 报 `coherency mode 31 (none)`，所以 coherent 类型要走 `/dev/dma_heap/system-uncached`，cached 类型走 `/dev/dma_heap/system`，且映射者必须自己做 `DMA_BUF_IOCTL_SYNC`。

---

## 0002 · vkr_device_destroy mutex 顺序

**解决**：上游真 bug —— `vkr_device_destroy()` 在对象清理循环**之前**就销毁了 `dev->object_mutex`，而清理循环里的 `vkr_device_remove_object` 要锁这个 mutex。

**症状**（不打）：glibc 下是静默 UB；**bionic FORTIFY 下必崩**：
```
pthread_mutex_lock called on a destroyed mutex
```

**做法**：把 mutex 销毁移到清理循环之后（一个 hunk）。

**出处**：Haven 已定位并准备上游 MR；上游 `b7255563` 引入，由 `7d81b255` 引入该 bug。

**xaga 注记**：这条对本项目**必打**——宿主侧是 bionic，一定会撞上。而且触发条件很常见：应用退出/崩溃时没释放所有 Vulkan 对象。

---

## 0003 · venus vtest coherency

**解决**：venus 的 vtest renderer 把 app 内存映射为 host3d dma-buf 的 `mmap(MAP_SHARED)`，并宣称 `HOST_COHERENT`，但 `vtest_bo_flush` / `vtest_bo_invalidate` 是**字面意义上的空函数**（上游注释承认 "we know vtest can lie"）。

**症状**（不打）：ARM 上 guest CPU 对 per-frame streamed 数据的 cached 写，在 Mali GPU 读取前没写回 dma-buf → 着色器读到陈旧/垃圾的 MVP 矩阵 → 几何体被变换到屏幕外。

表现为：**帧率正常但约 2/3 的帧是空的**（只有 clear 色）。这在静态网格上可能看不出来，一动画就暴露。

**做法**：追踪映射的 host-visible BO，每次 vtest submit 前对它们的范围做 `dc cvac`（clean to Point of Coherency）。默认开启，留一个 `HVN_VENUS_NO_FLUSH` 之类的 kill-switch。

**实测效果**（Haven R7，Pixel 9 Pro / Mali-G715）：jellyfish 从 **5/24 → 24/24** 有内容的帧；build/shading/texture 不受影响；vkcube 仍 240/240。

**出处**：[Haven `gpu-acceleration.html`](https://glasshaven.github.io/Haven/gpu-acceleration.html)（R5–R7）

**xaga 注记**：本机 PanVK 日志显示 `coherency mode 31 (none)`、`GPU not IO-coherent`，说明 G610 同样非一致 —— 这条 patch 大概率**必须打**。但注意这是 **guest 侧 venus ICD** 的修改（`vn_renderer_vtest.c`），不是宿主 renderer 的。

---

## 可选 · Mali 兼容层（不是 patch，是一整个目录）

路线 A（vmvga）需要。DXVK 在 Mali 上会因缺 6 个特性被拒。

从 [DroidHost `tools/venus/layer`](https://github.com/linuszz/DroidHost) 移植：
`layer.c` / `pipeline.c` / `spirv.c` / `bc.c` + `VkLayer_droiddeck_mali_compat.json`

| 特性 | 处理 |
|---|---|
| `fillModeNonSolid` | LINE / POINT 按 FILL 画 |
| `multiViewport` | 报 16，只保留第一个 |
| `robustBufferAccess2` | 降级 `robustBufferAccess` v1 |
| `shaderClipDistance` | 逐管线：末级预光栅阶段写 varying → 片元读 + `OpKill` |
| `shaderCullDistance` | 丢弃 |
| `dualSrcBlend` | SRC1 因子 → source alpha |
| `textureCompressionBC` | **先关**（CPU 解码极慢，先求能跑） |

---

## 许可

三份 patch 分别源自 Haven（AGPL-3.0 项目，但 patch 本身是 Mesa/virglrenderer 的 MIT 衍生）与 DroidHost（见其仓库许可）。归档时保留原作者与出处链接；本仓库的 MIT 只覆盖本目录下的说明文字。
