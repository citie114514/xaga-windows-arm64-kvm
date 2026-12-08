# 突破：venus render server 成功启动（vrend 已跳过）

> 2026-12-08 实测。补丁 0004 + 0005 + 0006。

---

## 成果

之前一直卡在：

```
EGL is not supported on this platform
failed to initialize vrend winsys
virgl could not be initialized: -1
```

打完 3 个补丁后：

```
root  15507  15484  ... qemu-system-aarch64
root  15531  15507  ... virgl_render_server      ← 子进程成功 fork
```

`virgl_render_server` 的 ppid 就是 QEMU，说明 `proxy_renderer_init()`
走到了 fork 那一步 —— **venus 通道建立了**。

`virgl_render_server` 已加载 `libvulkan.so`（尚未创建 Vulkan 设备，是 lazy 的）。

---

## 三个补丁的分工

### 0002（之前就有）· Android EGL

让 `qemu_egl_display` 非空，`display_opengl = 1`，
`virtio-gpu-gl-pci` 才能通过 `realize`。

### 0004 · venus 时带 NO_VIRGL

```c
if (virtio_gpu_venus_enabled(g->parent_obj.conf)) {
    flags |= VIRGL_RENDERER_VENUS | VIRGL_RENDERER_RENDER_SERVER;
    /* QEMU_VENUS_NO_VREND=1 时追加 */
    flags |= VIRGL_RENDERER_NO_VIRGL;
}
```

virglrenderer 自己就有这个开关（`src/virglrenderer.c:897`）：

```c
if (!state.vrend_initialized && !(flags & VIRGL_RENDERER_NO_VIRGL)) {
    ret = vrend_renderer_init(...);      /* 被跳过 */
}
```

### 0005 · 不注册 get_egl_display 回调

这是关键的一步。virglrenderer 有**第二段** winsys 初始化，
**没有** `NO_VIRGL` 保护：

```c
/* src/virglrenderer.c */
if (!state.winsys_initialized && !state.external_winsys_initialized &&
    state.cbs && state.cbs->version >= 4 && state.cbs->get_egl_display) {
    egl_display = state.cbs->get_egl_display(cookie);
    ret = vrend_winsys_init_external(egl_display);
    if (ret) {
        virgl_error("failed to initialize vrend winsys");   /* ← 撞这里 */
        goto fail;
    }
}
```

触发条件正是 QEMU 这段：

```c
if (qemu_egl_display) {
    virtio_gpu_3d_cbs.version = 4;
    virtio_gpu_3d_cbs.get_egl_display = virgl_get_egl_display;
}
```

0002 让 `qemu_egl_display` 非空 → 回调被注册 → 走进上面那段 → 失败。

所以 0005 在 `QEMU_VENUS_NO_VREND=1` 时把 `get_egl_display` 置空，
让第二段整体跳过。`version` 仍保持 4，fence 回调照常（venus 需要）。

### 0006 · venus-only 时不公布 VIRGL capset

原本 `VIRGL is always supported` 是无条件的。NO_VIRGL 下 vrend 没初始化，
guest 一查 virgl capset 就拿到 `ILLEGAL_CMD`。

---

## 实测数据

| 场景 | read_bytes | 结果 |
|---|---|---|
| 纯 nographic（无 GPU） | 51 MB | ✅ 完整启动到 systemd |
| virtio-gpu-pci（2D） | 148 MB | ✅ 启动到 cloud-init |
| virtio-gpu-gl-pci + venus | 71 MB | ⚠️ 卡住（见下） |

串口里能看到：

```
VirtioGpuSendCommandWithReply: Request=0x103 Response=0x1203 (expected 0x1100)
```

`0x103` = `VIRTIO_GPU_CMD_GET_CAPSET`，`0x1203` = `VIRGL_ERROR_CTX_ILLEGAL_CMD`。
这句**无害**，boot 会继续（2D 那次也有，照样启动完）。

---

## 还没解决的

### ① `virtio-gpu-gl-pci` 让 guest 卡在 71 MB

2D 能启动到 cloud-init（148 MB），GL 版本停在 71 MB，
QEMU 满负荷空转（10 秒吃 9.8 秒 CPU），read_bytes 不再增长。

说明 guest 内核在 virtio_gpu 探测阶段打转。
怀疑是 `VIRTIO_GPU_F_VIRGL` 特性被置上、但我们不公布 VIRGL capset，
内核等不到想要的东西。

**下一步**：试试保留 VIRGL/VIRGL2 capset（回退 0006），
只让 context 创建失败而不是 capset 查询失败。

### ② guest DNS 不通

```
Err:1 http://ports.ubuntu.com/ubuntu-ports noble InRelease
  Temporary failure resolving 'ports.ubuntu.com'
```

QEMU slirp 默认读宿主机的 resolv.conf，Android 上那个格式不标准，读不到。
AtlasVM 的做法是自带 `resolv.conf` + `SLIRP_RESOLV_CONF` 环境变量 —— 值得照抄。

**修法**：`-netdev user,...,dns=223.5.5.5`

### ③ SSH 连不上

`Connection timed out during banner exchange` —— TCP 握手成功（slirp 转发了），
但 guest 的 sshd 没回 banner。可能是 sshd 还在生成 host key（TCG 很慢），
或者 guest 网络没配好。

---

## 下一步

1. 修 DNS：netdev 加 `dns=223.5.5.5`
2. cloud-init 去掉 `packages:`（TCG 下 apt 太慢），改成只开 sshd + 设密码
3. 用 `-serial unix:...,server` 做交互式串口控制台，绕开 SSH 依赖
4. GL 卡住的问题：试回退 0006


---

## 隔离测试结论（2026-12-08 补）

用四个配置做对照，把问题范围缩到最小：

| 配置 | read_bytes | 串口 | 结果 |
|---|---|---|---|
| `-nographic` 无 GPU | 51 MB | 42 KB | ✅ 完整启动 |
| `virtio-gpu-pci` + `-display none` | 148 MB | 47 KB | ✅ 启动到 cloud-init |
| `virtio-gpu-pci` + `-display egl-headless,gl=on` | 123 MB | 43 KB | ✅ 启动 |
| `virtio-gpu-gl-pci,venus=on,blob=on` + egl-headless | 83 MB | **488 B** | ❌ 卡死 |

### 结论一：egl-headless 不是问题

2D 设备配 `-display egl-headless,gl=on` 照样启动（43 KB 串口输出）。
所以 0002 的 Android EGL 补丁是好的，问题不在显示后端。

### 结论二：卡在 `virtio-gpu-gl-pci` 设备本身

GL 版本串口只有 488 字节（全是 EDK2 固件输出，**内核一个字都没打**），
read_bytes 停在 83 MB，vCPU 满转。

**线程级证据**：

```
/proc/<pid>/task/* 的 CPU tick
  4472  CPU 0/TCG      ← guest vCPU 0 在空转
   440  qemu-system-aar
     5  CPU 1/TCG
```

是 **guest 侧**在转，不是 QEMU 主线程。而且卡在内核初始化串口之前。

### 结论三：venus 强制要求 blob + hostmem，没法绕开

```
-device virtio-gpu-gl-pci,venus=on,romfile=
→ venus requires enabled blob and hostmem options
```

想单独测 blob 也不行 —— 2D 设备做 blob 需要 udmabuf：

```
-device virtio-gpu-pci,blob=on,hostmem=256M
→ warning: open /dev/udmabuf: No such file or directory
→ need rutabaga or udmabuf for blob resources
```

Android 没有 `/dev/udmabuf`，这条路在 2D 上走不通。

### 串口那条错误的真实含义

```
VirtioGpuSendCommandWithReply: Request=0x103 Response=0x1203 (expected 0x1100)
```

- `0x103` = `VIRTIO_GPU_CMD_GET_CAPSET`
- `0x1203` = `VIRTIO_GPU_RESP_ERR_INVALID_RESOURCE_ID`
- 来自 QEMU 的 `virgl_cmd_get_capset()`：

```c
virgl_renderer_get_cap_set(gc.capset_id, &max_ver, &max_size);
if (!max_size) {
    cmd->error = VIRTIO_GPU_RESP_ERR_INVALID_PARAMETER;   /* 出错返回 */
    return;
}
```

NO_VIRGL 下 vrend 没初始化，`max_size` 为 0，所以回错误。
**这句只出现一次**，说明固件已经放弃，不是死循环的来源。

### 结论四：guest 内存降到 768 MB 后 adbd 不再被杀

之前用 1536 MB 时，每跑一轮 VM 就把 adbd 挤进 OOM（手机 ping 通但 ADB 全关）。
降到 768 MB 后连跑多轮，adbd 存活 4573 秒没断。

这印证了「无线调试会断」的真正机制是**内存压力**，不是无线调试本身。

### 下一步方向

1. **换 guest 内核**：Ubuntu 24.04 是 6.8，venus 相关支持较新。
   试 25.10（6.17）或自己编 6.16+ 内核。
2. **查 blob 路径**：GL 设备的 blob 走 virglrenderer，NO_VIRGL 下
   `virgl_renderer_resource_create_blob` 可能返回错误让 guest 卡住。
   可以考虑给 blob 命令也加降级处理。
3. **试 `hostmem` 调小 / 换 `max_hostmem`**，排除内存映射问题。
