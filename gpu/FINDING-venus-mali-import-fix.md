# venus 设备内存分配的真因与修复（Mali 导入式分配）

> 2026-12-10 / 12-11 凌晨。对应 goal `goal-f5a59ec9`。
> 状态：**部分攻克** —— 分配通了，映射仍断，且会崩 guest。下面每一条都标了实测依据。

---

## 0. 一句话

之前所有 venus 尝试都卡在「设备内存分配」，我一直以为要修 guest 的 blob 协议。
**真因在宿主侧：厂商 Mali 驱动不能导出任何内存，必须由宿主自己从 `/dev/dma_heap/*` 分配 dma-buf 再导入。**

---

## 1. 我之前判断错在哪

| 我的旧结论 | 实测真相 | 依据 |
|---|---|---|
| 厂商 Mali 是 Vulkan 1.1.177，`features=0x4`，能力弱 | **Vulkan 1.4.363，DXVK 要的 9 项特性全部齐备** | `dmabuf_import_test`（本文 §2） |
| Mali `exportable=0` → 无 root 就没有 Vulkan | **能导入**。宿主自分配 dma-buf 再导入即可，全程不需要 root | 同上 |
| 卡点是 guest 从不发 `RESOURCE_CREATE_BLOB` | 那只是表象；换掉宿主渲染器后 guest 立刻开始发 0x10a / 0x203 / 0x207 / 0x10c | §4 |

**旧读数为垃圾的原因**：早期探针的 `VkPhysicalDeviceProperties` 只声明了 6 个字段，驱动写越界，
读出来全是内存残值。这次用 2048 字节尾缓冲才拿到真值。

> 教训（第三次重复同一个毛病）：**工具给出反常数字时，先怀疑工具，再怀疑被测对象。**

---

## 2. 地基验证：Mali 能导入 dma_buf（`dmabuf_import_test`）

`gpu/releases/dmabuf_import_test.c`，NDK 编译，**普通 shell 用户（无 root）** 运行：

```
device: Mali-G610 MC6  api=1.4.363  driver=0x6802063
features: geometryShader=1 tessellationShader=1 fillModeNonSolid=1
          multiViewport=1 shaderClipDistance=1 shaderCullDistance=1
          robustBufferAccess=1 dualSrcBlend=1 textureCompressionBC=1
exts: dma_buf=1  external_memory_fd=1  dedicated=1  (total 185)

memory types: type 0 = DEVICE_LOCAL
              type 1 = DEVICE_LOCAL|HOST_VISIBLE|HOST_COHERENT
              type 2 = DEVICE_LOCAL|HOST_VISIBLE|HOST_CACHED

heap system            -> import VK_SUCCESS, map VK_SUCCESS
heap system-uncached   -> import VK_SUCCESS, map VK_SUCCESS
heap mtk_mm            -> import VK_SUCCESS, map VK_SUCCESS
heap mtk_mm-uncached   -> import VK_SUCCESS, map VK_SUCCESS
```

结论：
1. 四个 heap 都能分配 + 导入 + 映射，**root 与非 root 结果一致**。
2. 本机 `/dev/dma_heap/` 里 **`system` 和 `system-uncached` 都存在**（早先以为没有，是 `ls` 截断误读），
   另有联发科专属的 `mtk_mm` / `mtk_mm-uncached` / `mtk_prot_*` / `mtk_svp_*`。
3. DXVK 在 Mali-G715/G925 上缺的那 7 项特性，**G610 上不缺** —— 兼容层在本机大概率不必需。

---

## 3. 编译：没有 WSL 也能编出 Android 版 virglrenderer

**前提变化**：本次会话 WSL 完全不可用（`Wsl/E_ACCESSDENIED`，WslService 在跑但客户端被沙箱挡住；
`schtasks` 也不可用）。改用 **Windows 侧 NDK r27.1 交叉编译**。

产物（venus-only，不含 vrend）：

| 文件 | 大小 |
|---|---|
| `libvirglrenderer.so` | 2,883,120 B |
| `virgl_render_server` | 2,847,808 B |
| `virgl_test_server` | 154,536 B |

构建要点（详见 `gpu/virgl-venus-android/README.md`）：

1. meson 交叉文件 `system = 'android'` → 这样 `with_host_windows` 为假，`vtest` 才会被编译。
2. `epoxy` 与 `dl` 的依赖查找改为 `required: false`（NDK 没有 epoxy）。
3. `src/meson.build`：`virgl_sources += vrend_sources` 改为仅在 `have_egl or have_glx` 时加入，
   否则用 `vrend_stub.c`（32 个符号的空实现）。
4. 补 3 个平台私有头的桩：`log/log.h`、`cutils/properties.h`、`epoxy/gl.h`。
5. `-DHAVE_TIMESPEC_GET -DHAVE___BUILTIN_FFS -DHAVE___BUILTIN_FFSLL`。
6. `-Db_lundef=false -Dc_link_args="-ldl -llog"`。

---

## 4. 修复：宿主自己分配 dma-buf 再导入

`src/venus/vkr_device_memory.c` 的 `#else /* !ENABLE_GBM_ALLOCATION */` 分支
原本是三个「minigbm_allocation is not enabled」的空桩。改为：

- `vkr_dma_heap_alloc(name, size)`：`open("/dev/dma_heap/<name>")` + `DMA_HEAP_IOCTL_ALLOC`
- heap 选择：缓存型（`HOST_CACHED` 且非 `HOST_COHERENT`）走 `system`；
  一致性型走 `system-uncached`（guest 不做 `DMA_BUF_IOCTL_SYNC`，用缓存堆会出现缓存行级撕裂）
- 回退顺序：`system` / `system-uncached` → `mtk_mm-uncached` → `mtk_mm`
- fd 塞进 `out_gbm_bo` 槽（`(void *)(intptr_t)fd`），复用已有的 `vkr_gbm_bo_destroy` 关闭路径
- 导出时走已有的 `mem->gbm_bo` 分支，直接 `vkr_gbm_bo_get_fd`

### 实测结果（QEMU 命令统计对比）

| 命令 | 旧渲染器 | 新渲染器 |
|---|---|---|
| `RESOURCE_CREATE_BLOB` (0x10a) | **0** | **1** |
| `CTX_CREATE` (0x203) | **0** | **1** |
| `RESOURCE_CREATE_3D` (0x108) | 0 | 1 |
| `RESOURCE_MAP_BLOB` (0x10c) | 0 | 4 |
| `SUBMIT_3D` (0x207) | 0 | 6 |

**guest 侧的 venus 从「完全不说话」变成真的在跑 venus 协议。**

### guest 内实测（`venus_memtest`）

```
device[0]: Virtio-GPU Venus (Mali-G610 MC6)
memory types: 3, heaps: 1
  vkCreateDevice(...) -> 0 (SUCCESS)

=== 1. 每种内存类型的 vkAllocateMemory ===
  type 0 -> 0 (SUCCESS)      <<< 这就是以前一直失败的地方，现在通过
  type 1 -> 0 (SUCCESS)
  type 2 -> 0 (SUCCESS)
```

**三种内存类型的 `vkAllocateMemory` 全部成功** —— 这标志着「设备内存分配」这一关过去了。
`vulkaninfo --summary` 也能完整列出：

```
deviceName  = Virtio-GPU Venus (Mali-G610 MC6)
driverID    = DRIVER_ID_MESA_VENUS
apiVersion  = 1.4.307
```

---

## 5. 仍未解决（明确记录，不装成功）

### 5.1 `vkMapMemory` 断在 `RESOURCE_MAP_BLOB`

第一轮测试观察到：

```
virgl_render_server: vkr: mem is not exportable
virtio_gpu_virgl_process_cmd: ctrl 0x10c, error 0x1200
```

含义：该次分配的 `mem->valid_fd_types` 是 **0**，两个分支都没设上。
**但这一次是 type 0**（`DEVICE_LOCAL` 无 `HOST_VISIBLE`）——
按 Vulkan 规范这种内存本来就不能 map，宿主返回「不可导出」是**正确行为**，不是 bug。

真正的问题在 type 1（`HOST_VISIBLE`）上，见 §5.2：映射建立了，但底层没有 backing。

### 5.2 映射成功但底层无 backing → guest 内核崩

第一轮测试里 `map -> -5` 出现在 **type 0**（`DEVICE_LOCAL` 无 `HOST_VISIBLE`）上，
那是我测试写错 —— 按规范这种内存本来就不能 map，宿主报 `mem is not exportable` 是**正确行为**。

把测试改成「只 map 有 `HOST_VISIBLE` 的类型」后重跑：

```
type 0 -> 0 (SUCCESS)
    (无 HOST_VISIBLE，按规范不可 map，跳过)
type 1 -> 0 (SUCCESS)      <- 然后卡住/崩
```

宿主日志这次**没有** `vkr:` 报错，直接是 guest 崩：

```
error: kvm run failed Bad address
 PC=0000ffe8e220a8f4 X00=0000ffe8e184f000 X01=00000000000000a5
 X21=0000000000100000 X22=0000000000000002
 PSTATE=0000000020001000 --C- EL0t
```

解读：

- `X01 = 0xa5` 正是测试里 `memset(ptr, 0xA5, 1 MiB)` 的填充值
- `X21 = 0x100000` 正是 1 MiB 的分配大小
- `X00` 是目标地址，`PSTATE` 显示 EL0t（用户态）

**结论：`vkMapMemory` 拿到了地址，映射看起来建立成功，但底层没有真正的 backing 页，
一写就 fault。** 这不是 venus 侧分配的问题，而是 QEMU 把 blob 映射到 guest
hostmem 窗口的那一段没有真正落到我们导出的 dma_buf 上。

下一步该查的地方（留给下一次）：

1. QEMU `virtio-gpu` 对 `VIRTGPU_BLOB_MEM_HOST3D` 的映射路径：
   是否用 `mmap(fd)` 直接映射，还是另建共享内存文件再拷。
2. `VIRGL_RENDERER_BLOB_FLAG_USE_MAPPABLE` 与 `USE_CROSS_DEVICE` 的组合是否与 QEMU 期望一致。
3. `hostmem=256M` 是否太小，导致 blob 落在窗口外。
4. `vkr_device_memory_export_blob()` 返回的 `map_info`（我们给的是 `MAP_CACHE_WC` / `CACHED`）
   是否与 QEMU 的映射方式匹配。

**这是必须解决的稳定性问题**：映射失败必须是「干净失败」，不能把 guest 打死。

### 5.3 `vkmark` / `vkcube` 未能出分

`vkmark` 需要 DRI3 做 present，Xvfb 没有；`MESA_VK_WSI_DEBUG=sw` 能绕开 DRI3 检查，
但在映射问题解决前会卡在提交上。**没有拿到任何 venus 帧率数字**。

---

## 6. 下一步（按优先级）

1. 修 `valid_fd_types` 为空的问题（§5.1），拿到 `vkMapMemory` 成功。
2. 修映射失败的崩溃路径（§5.2），保证失败可恢复。
3. `vkmark --size 320x240` 出分 → 这才是「venus 真正可用」的判据。
4. 之后才是 Windows 侧：`viogpu3d`（`arehnman/yttrium-virtio-gpu` 的 ARM64 发布包）
   + Windows Venus ICD → DXVK。

---

## 7. 复现方式

```sh
# 1) 宿主侧
sh /data/local/tmp/boot-venus-fix.sh 256M

# 2) guest 侧（/dev/dri/renderD128 是 root:render，普通用户要 sudo）
sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json \
         VN_PERF=no_fence_feedback \
         vulkaninfo --summary
```

宿主日志：`/data/local/tmp/vm/qkvm.log`（QEMU stderr，含 `vkr:` 输出）
guest 串口：`/data/local/tmp/vm/kvm-fix.log`

---

## 8. 附：vtest 走网络这条路已被证伪

一度想用 DroidDeck 的 vtest 传输绕开 virtio-gpu，实测不可行：

```
MESA-VIRTIO: debug: invalid cmsghdr
```

**vtest 用 `SCM_RIGHTS` 传 fd，TCP 中继无法携带文件描述符。**
跨 VM 边界只能走 virtio-gpu 的 blob 资源通道。这条记录省掉下次重复踩坑。
