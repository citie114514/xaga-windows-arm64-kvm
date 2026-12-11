# virgl-venus-android

xaga 用的 **venus-only virglrenderer**（Android aarch64），以及为它做的源码改动。

配套文档：[`../FINDING-venus-mali-import-fix.md`](../FINDING-venus-mali-import-fix.md)
一键构建：[`../scripts/build-virgl-venus-android-win.sh`](../scripts/build-virgl-venus-android-win.sh)

---

## 为什么需要自己编

venus 渲染器要把设备内存交给 guest，标准做法是让 GPU 驱动**导出** dma-buf。
但本机厂商 Mali 驱动 `VkExternalMemoryProperties` 报 dma_buf **features = 0x4（仅可导入）**，
opaque fd 什么都不报 —— **它不能导出任何内存**。

所以宿主必须自己从 `/dev/dma_heap/*` 分配 dma-buf，再**导入**给驱动。
上游 virglrenderer 在 Android 上走 minigbm，而 NDK 环境没有 minigbm，
该分支是三个空桩（只会打印 `minigbm_allocation is not enabled`）。本目录就是把这个洞补上。

---

## 改了什么（4 处）

### 1. `src/venus/vkr_device_memory.c` —— dma-heap 分配器

把 `#else /* !ENABLE_GBM_ALLOCATION */` 里的三个空桩换成真实实现：

| 函数 | 行为 |
|---|---|
| `vkr_dma_heap_alloc(name, size)` | `open("/dev/dma_heap/<name>")` + `DMA_HEAP_IOCTL_ALLOC` |
| `vkr_gbm_bo_get_fd(gbm_bo)` | 把 `gbm_bo` 槽里存的 fd 取回来 |
| `vkr_gbm_bo_destroy(gbm_bo)` | `close(fd)`（复用已有的释放路径） |
| `vkr_gbm_get_fd_info_from_allocation_info()` | 分配 dma-buf，返回 `VkImportMemoryFdInfoKHR{DMA_BUF}` |

heap 选择策略：

- **缓存型**（`HOST_CACHED` 且非 `HOST_COHERENT`）→ `/dev/dma_heap/system`
  WSI 软件路径会从这块内存回读帧，缓存堆比非缓存快约一个数量级。
- **一致性型** → `/dev/dma_heap/system-uncached`
  guest 映射后不做 `DMA_BUF_IOCTL_SYNC`，用缓存堆会出现缓存行粒度的画面撕裂。
- 回退链：`system` / `system-uncached` → `mtk_mm-uncached` → `mtk_mm`
  （联发科机型有专属 heap，别家没有 `system` 时能兜住）

fd 直接塞进 `out_gbm_bo`（`(void *)(intptr_t)fd`），
这样 `vkr_device_memory_export_blob()` 里已有的 `mem->gbm_bo` 分支会原样用它，
不需要改导出逻辑。

### 2. `src/src/vrend_stub.c`（新增）—— vrend 符号桩

venus-only 构建不编 vrend（它依赖 libepoxy，NDK 没有），
但 `src/virglrenderer.c` 仍然引用 32 个 `vrend_*` / `vrend_winsys_*` 符号。
Android 的链接器在**加载时**就要求全部符号可解析，所以必须有实现。

32 个桩函数返回失败值，并在**第一次被调用时**往 stderr 打一行
`vrend stub reached: <name>` —— 正常情况下永远不该出现；
一旦出现就说明 venus 路径走到了不该走的分支。

### 3. `src/src-meson.build` —— vrend 条件编译

```meson
if have_egl or have_glx
   virgl_sources += vrend_sources
else
   virgl_sources += ['vrend_stub.c']
endif
```

### 4. `src/meson.build` —— 依赖降级

```meson
epoxy_dep = dependency('epoxy', version: '>= 1.5.4', required: false)
dl_dep    = cc.find_library('dl', required : false)
```

---

## `stubinclude/` —— 三个 NDK 不提供的平台私有头

| 桩 | 原因 |
|---|---|
| `log/log.h` | Mesa 的 `os_misc.c` 在 `DETECT_OS_ANDROID` 下包含它；NDK 只有 `<android/log.h>`。桩里把 `ALOGV/ALOGD/ALOGI/ALOGW/ALOGE/ALOGF/LOG_PRI` 映射到 `__android_log_print` |
| `cutils/properties.h` | 同上；桩里 `property_get` 返回默认值 |
| `epoxy/gl.h` | `vrend_renderer.h` 无条件包含它，但只用到 6 个标量类型（`GLbitfield GLenum GLint GLint64 GLsizei GLuint`），桩里从 `<GLES3/gl3.h>` 取 |

---

## `android-aarch64.cross`

关键一行是 `system = 'android'`：

```meson
with_host_windows = host_machine.system() == 'windows'
...
if not with_host_windows
   subdir('vtest')
endif
```

交叉编译时 `host_machine` 是目标（android），不是构建机（windows），
所以 `vtest` 会被编译 —— 这正是我们需要的。

### API level 必须 ≥ 30

交叉文件里用的是 `aarch64-linux-android30-clang`，**不是 29**。

原因：`memfd_create()` 是 **Android API 30** 才引入的。
meson 通过 `cc.has_function('memfd_create')` 决定是否定义 `HAVE_MEMFD_CREATE`，
而 venus 的整个 udmabuf 分支是：

```c
#if defined(HAVE_LINUX_UDMABUF_H) && defined(HAVE_MEMFD_CREATE)
#include <linux/udmabuf.h>
...
```

用 API 29 编译时 `HAVE_MEMFD_CREATE` 不会被定义，
**整个 udmabuf 路径（包括 `vkr_udmabuf_init_once`）都不会编进二进制**。
后果：即使宿主内核打开了 `CONFIG_UDMABUF`，渲染器也不会用它，
现象和「内核没开」完全一样，极难排查。

验证方法：

```sh
grep HAVE_MEMFD_CREATE build/config.h      # 必须是 #define HAVE_MEMFD_CREATE 1
llvm-nm -C build/src/libvirglrenderer.so | grep udmabuf
```

实测各 API level：

| API | `memfd_create` |
|---|---|
| 29 | ❌ `call to undeclared function` |
| 30 / 31 / 33 | ✅ 可用 |

---

## 构建

```sh
bash gpu/scripts/build-virgl-venus-android-win.sh
```

需要：Android NDK r27.x、meson、ninja、git、python3（Windows 侧即可，**不需要 WSL**）。

实测产物：

| 文件 | 大小 |
|---|---|
| `libvirglrenderer.so` | 2,883,120 B |
| `virgl_render_server` | 2,847,808 B |
| `virgl_test_server` | 154,536 B |

配置摘要：`egl=false glx=false gbm=false venus=true render-server-worker=process`

---

## 部署

```sh
adb shell mkdir -p /data/local/tmp/venus2
adb push build/src/libvirglrenderer.so   /data/local/tmp/venus2/
adb push build/server/virgl_render_server /data/local/tmp/venus2/
adb push build/vtest/virgl_test_server   /data/local/tmp/venus2/
adb shell chmod 755 /data/local/tmp/venus2/*
```

QEMU 侧需要（见 `../scripts/boot-venus-fix.sh`）：

```sh
export LD_LIBRARY_PATH=/data/local/tmp/venus2:$QEMU_DIR   # 新库压过旧库
export RENDER_SERVER_EXEC_PATH=/data/local/tmp/venus2/virgl_render_server
export QEMU_VENUS_NO_VREND=1
```

`RENDER_SERVER_EXEC_PATH` 是必须的：venus 的 proxy 默认 fork `/libexec/virgl_render_server`，
Android 上没有这个路径，会静默失败（日志：`proxy: failed to exec /libexec/virgl_render_server`）。

---

## 已知限制

- **不含 vrend**：GL 路线仍用原来的 `libvirglrenderer.so`。两套二进制分开用，别混。
- **`vkMapMemory` 仍失败**：宿主报 `vkr: mem is not exportable`，
  因为 guest 那次走的是 `VkImportMemoryResourceInfoMESA` 路径，`valid_fd_types` 为 0。
  详见 FINDING 文档 §5.1。
- **映射失败会把 guest 打死**（`kvm run failed Bad address`）。稳定性问题，未修。
