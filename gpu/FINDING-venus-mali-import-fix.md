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

### 5.0 先更正：之前的命令编号表全错了

从 QEMU 源码 `include/standard-headers/linux/virtio_gpu.h` 的
`enum virtio_gpu_ctrl_type` 算出的**权威编号**：

| hex | 命令 |
|---|---|
| 0x100 | GET_DISPLAY_INFO |
| 0x101 | RESOURCE_CREATE_2D |
| 0x102 | RESOURCE_UNREF |
| 0x103 | SET_SCANOUT |
| 0x104 | RESOURCE_FLUSH |
| 0x105 | TRANSFER_TO_HOST_2D |
| 0x106 | RESOURCE_ATTACH_BACKING |
| 0x107 | RESOURCE_DETACH_BACKING |
| 0x108 | GET_CAPSET_INFO |
| 0x109 | GET_CAPSET |
| 0x10a | GET_EDID |
| 0x10b | RESOURCE_ASSIGN_UUID |
| **0x10c** | **RESOURCE_CREATE_BLOB** |
| 0x10d | SET_SCANOUT_BLOB |
| 0x200 | CTX_CREATE |
| 0x201 | CTX_DESTROY |
| 0x202 | CTX_ATTACH_RESOURCE |
| 0x203 | CTX_DETACH_RESOURCE |
| 0x204 | RESOURCE_CREATE_3D |
| 0x205 | TRANSFER_TO_HOST_3D |
| 0x206 | TRANSFER_FROM_HOST_3D |
| 0x207 | SUBMIT_3D |
| **0x208** | **RESOURCE_MAP_BLOB** |
| 0x209 | RESOURCE_UNMAP_BLOB |

**之前的文档把编号全搞错了**：曾把 0x10a 当 CREATE_BLOB、0x10c 当 MAP_BLOB、
0x203 当 CTX_CREATE、0x108 当 CREATE_3D。实际日志里的 `0x10c` 就是
**CREATE_BLOB**，`0x208` 才是 MAP_BLOB。

按正确编号重读实测日志，结论完全不同：

| 命令 | 实测次数 | 正确含义 |
|---|---|---|
| 0x10c | 3 | guest 正常创建了 3 个 blob |
| 0x208 | 3 | guest 正常映射了 3 次 |
| 0x207 | 5–6 | SUBMIT_3D 正常 |
| 0x202 | 3 | CTX_ATTACH_RESOURCE 正常 |

也就是说：**venus 协议层是通的，guest 行为完全正常。**
之前「guest 从不发 blob 创建」的判断，是编号读错导致的误判。

### 5.1 真正的根因：宿主内核没有 `CONFIG_UDMABUF`

宿主侧实测（`virgl_render_server` 的 stderr）：

```
XAGA export_blob: blob_size 1048576 real_fd_size 1048576 fd_type 0
                  map_info 0x3 alloc_size 1048576 mem_type 1 flags 0x7
```

**宿主侧完全正确**：guest 要 1 MiB，我们给的 dma_buf 也是完整的 1 MiB
（`fd_type 0` = DMABUF）。

问题在 QEMU 把这块 dma-buf 当成 **guest RAM** 交给 KVM：

```c
// hw/display/virtio-gpu-virgl.c
ret = virgl_renderer_resource_map(res->base.resource_id, &data, &size);
memory_region_init_ram_ptr(mr, OBJECT(mr), "blob", size, data);
memory_region_add_subregion(&b->hostmem, offset, mr);
```

`memory_region_init_ram_ptr` 要求这块内存能作为 **KVM guest 物理内存**使用。
普通 dma-buf 不满足这个条件 —— **必须经 `udmabuf` 转一道**。

实测确认宿主内核：

```
# CONFIG_UDMABUF is not set
$ ls /dev/udmabuf
No such file or directory
```

这就是「只有第一页有 backing」的原因：guest 页表本身可写（第一页是页表所在页），
一旦访问 4096 之后就没有真实物理页，KVM 报 `Bad address`。

### 5.2 精确的 backing 边界（实测）

`venus_mapprobe.c` 逐点单字节写：

```
alloc 1 MiB type 1 -> 0 (SUCCESS)
map -> 0 (SUCCESS) ptr=0xef830b1ef000
  写 offset 0    ... OK (读回 0x40)
  写 offset 1    ... OK (读回 0x41)
  写 offset 4095 ... OK (读回 0x42)
  写 offset 4096 ... <崩溃>
```

**边界精确在 4096 字节 = 一页。**
这排除了「整个映射无效」和「大小算错」，指向「只有一页被真正映射」，
与「dma-buf 没经 udmabuf 转成 KVM 可用内存」完全吻合。

### 5.3 三条出路

| 出路 | 可行性 | 说明 |
|---|---|---|
| **A. 换内核，打开 `CONFIG_UDMABUF`** | 高 | 需要能换内核的设备（本项目已解锁 bootloader）。这是上游 venus + blob 的标准前提 |
| B. 改 QEMU，不用 `memory_region_init_ram_ptr` | 低 | 要另找一条「dma-buf → guest 可访问内存」的路径，等于自己实现 udmabuf |
| C. 退回 GL 路线（vrend） | 已完成 | 路线 ② 已验证可用，只是没有 Vulkan |

**A 是唯一现实解。** `CONFIG_UDMABUF` 是内核编译选项，不是模块开关，
必须换内核 —— 这与本项目已经做过的事（刷 tee、改 vendor_boot）属于同一类操作。

### 5.4 `vkmark` / `vkcube` 未能出分

`vkmark` 需要 DRI3 做 present，Xvfb 没有；`MESA_VK_WSI_DEBUG=sw` 能绕开 DRI3 检查，
但在映射问题解决前会卡在提交上。**没有拿到任何 venus 帧率数字。**

---

## 6. 一个必须记住的工具教训

`virgl_render_server` **静态链接** `libvirgl.a`，而 `virglrenderer.c` 的代码
只编进 `libvirglrenderer.so`。所以：

- 改 `virglrenderer.c` 后只替换 `.so` → **日志和行为都不会变**，渲染器用的是静态副本
- 判断方法：`grep -c XAGA build/server/virgl_render_server` 必须是 1 才算生效

我在这上面浪费了好几轮，反复「加了日志却看不到」，误以为日志没输出。
**教训：加日志后先确认日志字符串真的在那个二进制里。**

---

## 7. 下一步（按优先级）

1. **换内核打开 `CONFIG_UDMABUF`** —— 这是 venus 出帧的唯一前提。
   先确认 xaga 的内核源码是否可获取、能否自编。
2. 内核换好后重跑 `venus_mapprobe`，确认 1 MiB 全部可写。
3. `vkmark --size 320x240` 出分。
4. 之后才是 Windows 侧：`viogpu3d`（`arehnman/yttrium-virtio-gpu` 的 ARM64 发布包）
   + Windows Venus ICD → DXVK。

---

## 8. 复现方式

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

## 9. 附：vtest 走网络这条路已被证伪

一度想用 DroidDeck 的 vtest 传输绕开 virtio-gpu，实测不可行：

```
MESA-VIRTIO: debug: invalid cmsghdr
```

**vtest 用 `SCM_RIGHTS` 传 fd，TCP 中继无法携带文件描述符。**
跨 VM 边界只能走 virtio-gpu 的 blob 资源通道。这条记录省掉下次重复踩坑。
