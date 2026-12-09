# venus 提交路径崩溃：blob 拿不到 fd → render server SIGSEGV

> 2026-12-10。设备枚举和 VkDevice 创建都通了，但带 fence 的提交一路失败。
> 这篇记录**根因链**和已经定位到的每一环。

---

## 现象

guest 侧（最小测试 `fencetest`）：

```
vkCreateInstance   -> 0
vkCreateDevice     -> 0
vkCreateFence      -> -1  (VK_ERROR_OUT_OF_HOST_MEMORY)
vkQueueSubmit      -> 0
vkQueueWaitIdle    -> -1
```

`vkQueueWaitIdle` 内部会先惰性创建一个 fence，所以三个失败是同一个根。

---

## 根因链

### 第 1 环：proxy 拿不到 blob 的 fd

宿主 `virgl.log`：

```
proxy: invalid reply for blob 8
proxy: invalid reply for blob 11
proxy: invalid reply for blob 14
proxy: failed to send message: Broken pipe
proxy: failed to detach res 3
```

`src/proxy/proxy_context.c:371` —— `reply_fd_count == 0` 就打这句。
也就是 render server 对 `RENDER_CONTEXT_OP_CREATE_RESOURCE` 的回复
**没带 fd**。

### 第 2 环：venus 侧 blob 导出被尺寸检查拦掉

`virgl_render_server` 的 logcat（`render_log` → syslog）：

```
D virgl_render_server: vkr: mem dma_buf_size 0 < blob_size 4096
D virgl_render_server: vkr: mem dma_buf_size -1 < blob_size 4096
```

`src/venus/vkr_device_memory.c` 的导出路径：

```c
const off_t dma_buf_size = lseek(fd, 0, SEEK_END);
if (dma_buf_size < 0 || ((uint64_t)dma_buf_size < blob_size && !allow_zero)) {
    vkr_log("mem dma_buf_size %lld < blob_size %" PRIu64, ...);
    close(fd);
    return false;
}
```

**AHB 的 fd 不支持 lseek**，返回 0 或 -1。

### 第 3 环：render server SIGSEGV

```
Fatal signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x224
  in tid 6909 (vkr-ring-2), pid 6896 (virgl_render_server)

#00 libGLES_mali.so
#01 virgl_render_server  -> vkr_dispatch_vkCreateFence   (vkr_queue.c)
#02                      -> vn_dispatch_vkResetFences    (vkr_ring.c，内联折叠)
#03                      -> vkr_ring_thread
#04                      -> vkr_ring_stop
```

崩在 **venus 的 ring 线程调 Mali 的 `vkCreateFence`** 那一刻。
前面 blob 失败已经把设备状态搞坏了。

---

## 关键认识：venus 在 render server 里，不在 QEMU 里

一开始看 QEMU 进程有 `mali-mem-purge` / `mali-event-hand` 线程，
误判成「venus 跑在 QEMU 进程内」。**错了**——那些线程来自
`-display egl-headless,gl=on` 的 EGL 初始化。

证据链：

```
server/render_state.c:228   render_state_create_resource() -> vkr_renderer_create_resource()
src/venus/vkr_renderer.c    vkr_renderer_create_resource() -> vkr_context_create_resource()
```

venus 的资源创建/提交全在 render server。**改 venus 要重编
`virgl_render_server`，改 QEMU 的 fence 记账才动 QEMU。**

---

## 日志怎么打开（这步踩了很久）

venus 的 `vkr_log()` 走 `virgl_logv()`，而
`vkr_renderer_init()` 无条件 `virgl_log_set_handler(cbs->debug_logger, ...)`：

- QEMU 走 in-process 时 `debug_logger == NULL` → `log_cb` 被置空 → **日志全丢**
- render server 传的是 `render_state_cb_debug_logger` → `render_log()` → **syslog → logcat**

所以排查顺序是：

```bash
# render server（venus 本体）的日志在 logcat
adb shell su -c 'logcat -d | grep -E "vkr:|SIGSEGV"'
```

补丁 **0017** 让 `debug_logger` 为 NULL 时不要覆盖默认 logger，
这样 `VIRGL_LOG_FILE` + `VIRGL_LOG_LEVEL=debug` 也能落盘。
`virgl.log` 里能看到的 `proxy:` 开头的行就是 QEMU 侧 proxy client 的日志。

---

## 已加的补丁

| 编号 | 内容 | 作用 |
|---|---|---|
| 0014 | `vkr_device_destroy` 把 `mtx_destroy(&dev->object_mutex)` 挪到清理循环之后 | 原版是 upstream bug：清理时还要锁已销毁的 mutex，bionic FORTIFY 直接 abort |
| 0015 | 立即完成 fence 只处理非 `RING_IDX` 条目 | 0009/0012 用的是 `virtio_gpu_process_fenceq()`，会把排队中的 venus fence 一起完成 |
| 0016 | ~~QEMU 加 debug_logger~~ | **无效**：`struct virgl_renderer_callbacks` 没有这个字段，已回退 |
| 0017 | `debug_logger` 为空时不覆盖默认 logger | 让 `VIRGL_LOG_FILE` 生效 |
| 0018 | `VKR_NO_AHB=1` 时跳过 AHB 分配器 | 系统 Mali 原生支持 dma_buf 导出，不需要 AHB 那个妥协 |

---

## 关于 AHB 分配器（0001）的取舍

0001 是给 **PanVK** 用的：PanVK 在 Android 上导出的 dma_buf 没有尺寸
（`lseek` 返回 0），只能改用 `AHardwareBuffer` 拿 fd。

换成系统自带的 Mali 驱动后，这个妥协**反而成了障碍**：

| 驱动 | dma_buf 导出 | 该用哪条路 |
|---|---|---|
| PanVK (Turnip) | fd 无尺寸（lseek=0） | AHB（0001） |
| 系统 Mali 专有 | 真正的 dma_buf | 原生导出（0018 关掉 AHB） |

所以 0018 加了 `VKR_NO_AHB` 开关：置 1 时保留 `export_info`，
让 Mali 自己分配可导出的内存，`vkGetMemoryFdKHR` 拿到真 dma_buf，
`lseek` 能返回正确尺寸，尺寸检查自然通过。

---

## 一个让前面所有实验白跑的操作陷阱

`/data/local/tmp/venus/` 是 **`drwxr-xr-x root root`**，而 `adb push`
是以 **shell(2000)** 身份写的 —— 于是：

```
$ adb push virgl_render_server /data/local/tmp/venus/virgl_render_server
virgl_render_server: 1 file pushed, 0 skipped. (2848576 bytes in 0.030s)   ← 报告成功
$ adb shell su -c 'ls -la /data/local/tmp/venus/virgl_render_server'
-rwxr-xr-x 1 root root 2848488 2026-12-09 01:31                              ← 还是旧文件！
```

**push 报成功但文件没变**，于是 0014/0017/0018 和 0011 的修正全部
"没生效"，白排查了两轮。

正确姿势 —— 先落到 shell 可写的位置，再用 root 搬：

```bash
adb push virgl_render_server /data/local/tmp/vrs_new
adb shell su -c 'cp /data/local/tmp/vrs_new /data/local/tmp/venus/virgl_render_server
                 chmod 755 /data/local/tmp/venus/virgl_render_server'
# 必须核对 md5，不能只看 push 的 "1 file pushed"
```

同理，替换正在运行的二进制要先 kill 掉进程（否则 ETXTBSY）。
`/data/local/tmp/qemu-a64/` 是 777 所以那边的 push 一直是对的 ——
只有 `venus/` 这个 root 目录是坑。

---

## 复现命令

```bash
# guest 侧最小测试（源码 gpu/releases/fencetest.c）
gcc -O2 -o ~/fencetest ~/fencetest.c -lvulkan
sudo VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json ~/fencetest

# 宿主侧日志
adb shell su -c 'logcat -d | grep -E "vkr:|SIGSEGV|Fatal signal"'
adb shell su -c 'cat /data/local/tmp/vm/virgl.log'
```
