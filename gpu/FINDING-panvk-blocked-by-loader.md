# venus + PanVK 为什么在这台设备上起不来 —— 完整判定

> 2026-12-10 实测。这条补上了 STATUS.md 里「路线① 已通」和当前设备状态之间的缺口。

---

## 一句话

**PanVK 根本没法被选中** —— 这台是生产版 Android（`ro.debuggable=0`），
Vulkan loader 忽略 `VK_ICD_FILENAMES` / `VK_DRIVER_FILES`，只认
`ro.hardware.vulkan=mali` 指向的厂商驱动。

---

## 完整因果链

```
venus 需要宿主提供一个「能导出 dma_buf」的 Vulkan 驱动
  ├─ 厂商 Mali（libvulkan.mali.so）
  │    └─ ❌ features=0x4，只能 import 不能 export
  │       → blob 建不起来 → vkMapMemory -5 → 整条链失败
  └─ PanVK（libvulkan_panfrost.so）
       └─ ✅ advertise 了 VK_EXT_external_memory_dma_buf，能导出
          └─ ❌ 但在这台设备上 **加载不进来**（见下）
```

## 为什么 PanVK 加载不进来

实测三组：

| 做法 | 结果 |
|---|---|
| 不设变量（系统默认） | `GPU0: Mali-G610 MC6  api=1.1.177  vendor=0x13b5`（厂商驱动） |
| `VK_ICD_FILENAMES=.../panvk.json` | **同上** —— 变量被忽略 |
| `VK_DRIVER_FILES=.../panvk.json` | **同上** —— 变量被忽略 |

查证：

```
ro.debuggable        = 0          ← 生产版，loader 不读 ICD 覆盖变量
ro.hardware.vulkan   = mali       ← 只认这个
/vendor/etc/vulkan/icd.d/         ← 目录不存在
```

Android 的 libvulkan loader 在非 debuggable 构建下会**忽略**
`VK_ICD_FILENAMES`/`VK_DRIVER_FILES`，直接按 `ro.hardware.vulkan`
加载 `/vendor/lib64/hw/vulkan.mali.so`。

所以 `VK_ICD_FILENAMES` 写了也没用 —— 探针两次都报厂商驱动的签名
（`vendor=0x13b5 api=1.1.177`），PanVK 从来没被加载过。

## 对 venus 的直接影响

宿主 venus 拿到的永远是厂商 Mali 驱动 → 永远不能导出 dma_buf →
guest 的 `RESOURCE_CREATE_BLOB` 永远失败 → `vkMapMemory` 永远 -5。

**这和「无 root」无关** —— 即使有 root，只要 loader 不换驱动，venus 就用不了。

## 要真正跑通 venus + PanVK，需要其中之一

1. **可调试构建**（`ro.debuggable=1`）—— 那时 `VK_ICD_FILENAMES` 才生效
2. **替换 `/vendor/lib64/hw/vulkan.mali.so`** 或改 `ro.hardware.vulkan` —— 侵入性强
3. **给 virglrenderer 静态链接 PanVK**，绕过 Android loader 的 ICD 机制
   —— 最干净，但要改构建

## 工具

`gpu/releases/vkprobe.c` + `scripts/mkvkprobe.sh` ——
一个不依赖 NDK 头文件的最小 Vulkan 枚举器（纯 dlopen + 手写结构体），
用来判定「当前进程到底加载的是哪个 Vulkan 驱动」。
输出格式：

```
GPU0: name=Mali-G610 MC6  api=1.1.177  vendor=0x13b5 device=0xa8670000 type=1
```

换成 PanVK 应该报 `Mesa` / 不同的 vendorID 和 apiVersion。
**如果名字和 vendorID 没变，说明 ICD 没换成功。**

---

## 突破：PanVK 其实能用，只是装不进去

用自己写的 `vkprobe`（纯 `dlopen` + 手写结构体）实测三组：

| 做法 | 结果 |
|---|---|
| `dlopen(libvulkan.so)` 系统默认 | `api=1.1.177 vendor=0x13b5` ← 厂商 Mali |
| `dlopen(libvulkan_panfrost.so)` + `vk_icdGetInstanceProcAddr` | **`api=1.4.363`** ← **PanVK！能用！** |
| `unshare -m` + `mount --bind` PanVK → `/vendor/lib64/hw/vulkan.mali.so`，再 `dlopen(libvulkan.so)` | **`api=1.4.363`** ← 标准 loader 也能加载 PanVK |

**结论：PanVK 在这台机器上完全可用（Vulkan 1.4.363，比厂商的 1.1.177 高得多），
只是 Android loader 在 `ro.debuggable=0` 下不认 `VK_ICD_FILENAMES`。
用 mount namespace + bind mount 可以只对单个进程替换驱动。**

### 可用的做法（已写进 `scripts/render-server-panvk.sh`）

```sh
exec unshare -m /system/bin/sh -c '
    mount --bind /data/local/tmp/venus/panvk/libvulkan_panfrost.so \
                  /vendor/lib64/hw/vulkan.mali.so 2>/dev/null
    exec /data/local/tmp/venus/virgl_render_server "$@"
' sh "$@"
```

验证 namespace 生效：`ls -l /proc/<pid>/ns/mnt` 与自身不同即为独立命名空间。

### 顺带查清的 ICD 接口细节

PanVK 只导出三个符号：

```
vk_icdGetInstanceProcAddr
vk_icdNegotiateLoaderICDInterfaceVersion
vk_icdGetPhysicalDeviceProcAddr
```

**没有 `vkCreateInstance`**。直接 `dlsym` 拿不到，必须：

1. `vk_icdNegotiateLoaderICDInterfaceVersion(&ver)`（传 5）
2. `gipa(NULL, "vkCreateInstance")` ← 全局函数
3. 创建实例后 `gipa(instance, "vkEnumeratePhysicalDevices")` ← **实例级函数必须带 instance 查**，传 NULL 会返回 NULL

---

## 但是：venus 目前根本枚举不出来（新的问题）

把 render server 换成 PanVK 包装后，guest 里 `vulkaninfo` 仍然：

```
Failed to detect any valid GPUs
vkEnumeratePhysicalDevices failed with ERROR_INITIALIZATION_FAILED
```

guest 内核报 `response 0x1203 (command 0x103)` —— `GET_CAPSET` 返回 UNSPEC。

**A/B 对照：换回原版 render server（不用包装脚本）结果完全一样**
→ 不是包装脚本的问题，是 venus capset 压根没被公布。

QEMU 侧逻辑（`virtio-gpu-virgl.c:1628`）：

```c
if (virtio_gpu_venus_enabled(...)) {
    virgl_renderer_get_cap_set(VIRTIO_GPU_CAPSET_VENUS, &capset_max_ver, &capset_max_size);
    if (capset_max_size)
        virtio_gpu_virgl_add_capset(capset_ids, VIRTIO_GPU_CAPSET_VENUS);
}
```

`capset_max_size` 为 0 → 不公布 venus capset → guest 查不到 → UNSPEC。

而 render server 二进制里 venus 确实编进去了（`strings` 442 处匹配），
logcat 里却没有任何 venus 初始化日志。

**这与项目文档记录的「venus 已打通、vkcube 跑过」的基线不一致，
说明当前构建里 venus 初始化是坏的 —— 需要下一步排查。**
最可疑的是 0025–0037 这批改动里某个影响了 venus 初始化路径
（尤其 0030 在 `main()` 里加了 `ensure_std_fds()`）。

---

## ⚠️ 重要更正（2026-12-10 22:2x）：`VK_ICD_FILENAMES` 其实生效

本文前面写「生产版 Android 的 loader 忽略 `VK_ICD_FILENAMES`」—— **这是错的**。

### 真凶是我自己手写的 ICD json 用了相对路径

我写的是：

```json
{ "ICD": { "library_path": "./libvulkan_panfrost.so" } }
```

设备上原本那份（`/data/local/tmp/gpu/panvk.json`，2026-12-07 留下的）是：

```json
{ "ICD": { "library_path": "/data/local/tmp/gpu/libvulkan_panfrost.so" } }
```

用绝对路径那份测：

```
$ VK_ICD_FILENAMES=/data/local/tmp/gpu/panvk.json vkprobe
loaded: libvulkan.so
GPU0: name=Mali-G610 MC6  api=1.4.363  vendor=0x13b5 device=0xa8670000
```

**`api=1.4.363` = PanVK，加载成功了。**

相对路径被静默忽略（loader 解析不到就不加载这个 ICD，也不报错），
所以探针一直报厂商驱动的 `api=1.1.177` —— 我据此得出了「变量被忽略」的错误结论。

### 所以正确做法就是最简单的那个

```sh
export VK_ICD_FILENAMES=/data/local/tmp/venus/panvk/panvk.json   # json 里写绝对路径
export RENDER_SERVER_EXEC_PATH=/data/local/tmp/venus/virgl_render_server
```

**不需要 mount namespace，不需要 bind mount。**
`scripts/render-server-panvk.sh` 那套包装是多余的，可以不用。

### 教训

ICD json 里的 `library_path` **必须写绝对路径**。写相对路径不会报错，
只会静默不加载 —— 而失败现象（回落到厂商驱动）看起来就像「变量没生效」。

这条和之前那次「VNC 截图误判渲染 bug」是同一类错误：
**工具没按预期工作时，先怀疑工具，不要急着怀疑被测对象。**
