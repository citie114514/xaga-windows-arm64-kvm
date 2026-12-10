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
      map -> -5              （type 0 无 HOST_VISIBLE，按规范本就不能 map，是我测试写错）
  type 1 -> 0 (SUCCESS)
      （随后卡住）
```

`vulkaninfo --summary` 也能完整列出：

```
deviceName  = Virtio-GPU Venus (Mali-G610 MC6)
driverID    = DRIVER_ID_MESA_VENUS
apiVersion  = 1.4.307
```

---

## 5. 仍未解决（明确记录，不装成功）

### 5.1 `vkMapMemory` 断在 `RESOURCE_MAP_BLOB`

宿主日志给出决定性一行：

```
virgl_render_server: vkr: mem is not exportable
virtio_gpu_virgl_process_cmd: ctrl 0x10c, error 0x1200
```

含义：该次分配的 `mem->valid_fd_types` 是 **0**，两个分支都没设上。
说明 guest 这次走的是 `VkImportMemoryResourceInfoMESA`（`res_info` 非空），
于是 `(property_flags & HOST_VISIBLE) && !res_info` 整块被跳过 ——
**和我们之前观察到的「guest 导入一个自己没建的 res_id」是同一个根因**。

待办：让 guest 走正常的 blob 创建路径，而不是 import-resource 路径。
候选手段（未验证）：
- `VKR_NO_BLOB_ID_0=1`（旧版曾让 `SUBMIT_3D` 出现，但当时没产生 blob；新渲染器下值得重试）
- 让 `vkr_physical_device.c` 把「可导入 dma-buf」也报成 exportable（DroidDeck 的补丁做了这一步，
  理由是 gamescope 只保留 exportable modifier；对我们同样可能影响 guest 的路径选择）

### 5.2 guest 内核崩溃

映射失败后 guest 出现：

```
error: kvm run failed Bad address
 PC=0000ea548c06a8f4 ... PSTATE=0000000020001000 --C- EL0t
```

即 guest 在 EL0 访问了一个未被正确 backing 的地址。
**这是必须解决的稳定性问题**：映射失败必须是「干净失败」，不能把 guest 打死。
下一步应当在宿主侧把 `export_blob` 的失败路径改成显式报错（现在已经 return false，
但 QEMU 侧的 `RESOURCE_MAP_BLOB` 仍然给了 guest 一个映射区间）。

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
