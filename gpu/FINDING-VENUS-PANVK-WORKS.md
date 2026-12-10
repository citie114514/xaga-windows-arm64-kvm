# 🎯 venus + PanVK 打通了 —— 这是项目至今 venus 路线最好的状态

> 2026-12-10 22:00 实测

---

## 结果

guest 里：

```
$ sudo env VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json vulkaninfo --summary
GPU0:
	apiVersion         = 1.4.307
	deviceName         = Virtio-GPU Venus (Mali-G610 MC6)
	driverID           = DRIVER_ID_MESA_VENUS
```

宿主侧：

```
MESA: panvk: gpu_id 0xa8670000 variant 0 arch v10 model Mali-G610
vkr: ext mem dma_buf: features=0x6 exportFromImported=0x201 compatible=0x201 exportable=1
vkr: blob res=7 fd_type=2 res_fd=7 fcntl=1
vkr: blob res=8 fd_type=2 res_fd=7 fcntl=1
```

**关键对比**：

| | 厂商 Mali | PanVK |
|---|---|---|
| `features` | 0x4（只有 DEDICATED_ONLY） | **0x6** |
| `exportable` | **0** | **1** |
| apiVersion | 1.1.177 | **1.4.307** |

`exportable=1` 就是一切的关键 —— PanVK 能导出 dma_buf，所以 blob 能建起来、
fd 是有效的（`res_fd=7 fcntl=1`）。厂商驱动做不到，这就是之前所有失败的根。

---

## 打通它需要的四个修复（缺一不可）

### ① 让 render server 用上 PanVK（mount namespace + bind mount）

生产版 Android（`ro.debuggable=0`）的 libvulkan loader 忽略
`VK_ICD_FILENAMES` / `VK_DRIVER_FILES`，只按 `ro.hardware.vulkan=mali`
加载 `/vendor/lib64/hw/vulkan.mali.so`。

解法：`scripts/render-server-panvk.sh`

```sh
exec unshare -m /system/bin/sh -c '
    mount --bind /data/local/tmp/venus/panvk/libvulkan_panfrost.so \
                  /vendor/lib64/hw/vulkan.mali.so 2>/dev/null
    exec /data/local/tmp/venus/virgl_render_server "$@"
' sh "$@"
```

只影响 render server 这一个进程，进程退出后自动消失。

### ② guest 缺 `libvulkan_virtio.so`

ICD 清单 `/usr/share/vulkan/icd.d/virtio_icd.json` 指向
`libvulkan_virtio.so`，但镜像里**根本没装这个库**：

```
MESA-VIRTIO: debug: failed to open /dev/dri/renderD128   ← 先是这个
```

装 `mesa-vulkan-drivers` 解决：

```sh
sudo apt-get install -y mesa-vulkan-drivers
```

### ③ guest 用户没有 render 组权限

```
MESA-VIRTIO: debug: failed to open /dev/dri/renderD128
```

`/dev/dri/renderD128` 是 `crw-rw---- root:render`，而 `ubuntu` 用户
不在 `render` 组（`id | grep -c render` → 0）。

用 `sudo` 跑即可（或 `usermod -aG render ubuntu`）。

### ④ 别忘了 `VK_ICD_FILENAMES`

guest 里要显式指定 venus ICD（否则只看到 llvmpipe）：

```sh
export VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json
```

---

## 现在的状态：枚举通过，提交还差最后一步

`vkmark` 跑起来后：

```
MESA-VIRTIO: debug: stuck in ring seqno wait with iter at 4096
MESA-VIRTIO: debug: aborting on ring fatal error at iter 4096
```

宿主侧对应：

```
vkr: failed to import resource: invalid res_id 9
vkr: vkAllocateMemory resulted in CS error
vkr: ring_submit_cmd: vn_dispatch_command failed
```

**新的失败点比之前小得多**：res 7/8 都成功建了 blob，到 res 9 时
宿主说「没有这个 res_id」。也就是 guest 引用了一个宿主没建成的资源。

下一步：在 `vkr_context_create_resource` / `vkr_context_import_resource`
里打印 res_id 和结果，找出 res 9 为什么没建成。

---

## 与之前所有失败的关系

之前十几轮一直在用**厂商 Mali** 当 venus 后端，而它 `exportable=0`，
所以无论怎么改都走不通 —— 那些失败（`vkMapMemory -5`、
`RESOURCE_CREATE_BLOB UNSPEC`、`vkCreateFence OOM`）都是同一个根因的不同表现。

换成 PanVK 之后，这条根因消失了。剩下的 `invalid res_id 9` 是**另一类问题**，
范围小得多。

---

## 工具

- `gpu/releases/vkprobe.c` + `scripts/mkvkprobe.sh` ——
  最小 Vulkan 枚举器，能直接判定「当前进程实际加载的是哪个 Vulkan 驱动」
- `gpu/scripts/render-server-panvk.sh` —— PanVK 包装脚本
- `gpu/scripts/boot-venus-panvk.sh` —— venus + PanVK 启动脚本
