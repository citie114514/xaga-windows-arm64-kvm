import io
import os

DOC = r"C:\Users\citie\xaga-windows-arm64-kvm\gpu\FINDING-VENUS-PANVK-WORKS.md"

MARKER = "## 更正：不是跨上下文"

with io.open(DOC, encoding="utf-8") as f:
    s = f.read()

idx = s.find(MARKER)
if idx < 0:
    print("marker not found, nothing to fix")
    raise SystemExit(1)

head = s[:idx]

tail = """## 更正：不是跨上下文，是 res 7 压根没被创建

加上 ctx_id 之后拿到决定性数据：

```
create_resource ctx=2 res=3 size=135168  -> ok=1 type=2 fd=6
create_resource ctx=2 res=4 size=1048576 -> ok=1 type=2 fd=6
create_resource ctx=3 res=5 size=135168  -> ok=1 type=2 fd=7
create_resource ctx=3 res=6 size=1048576 -> ok=1 type=2 fd=7
failed to import resource: ctx=3 invalid res_id 7
```

**创建和导入都在 ctx=3**，所以不是跨上下文问题。

真正的事实是：**res 7 从来没有被创建过** —— 日志里没有
`create_resource ctx=3 res=7` 这一行。

### 意味着什么

guest 在 ctx=3 里建了 res 5/6（SHM 环形缓冲），然后
`vkAllocateMemory` 时带着 `VkImportMemoryResourceInfoMESA{resourceId=7}`
来导入 res 7 —— 但这个资源本该由 guest 先通过 DRM 接口
（`DRM_IOCTL_VIRTGPU_RESOURCE_CREATE_BLOB`）创建，QEMU 再调
`virgl_renderer_resource_create_blob` 转到宿主。

**这一步没发生。** 可能：

1. guest 的 Mesa 走了 `VIRTGPU_CCMD_PIPE_RESOURCE_CREATE`（CS 命令）而不是
   DRM ioctl，而宿主没处理这条命令
2. QEMU 侧的 blob 创建路径没把请求转下来
3. guest 的 venus 认为 `supports_blob_id_0` 就不用建资源，但宿主不认

### 下一步

在 QEMU 的 `virtio_gpu_virgl_resource_create_blob` 里加日志，
看 guest 到底有没有发 `RESOURCE_CREATE_BLOB` 命令下来。
如果没发 → 是 guest Mesa 的行为；如果发了但宿主没建 → 是 QEMU/virglrenderer 的转发问题。

### 这一轮的整体推进

```
之前：完全打不通（厂商 Mali exportable=0，blob 永远建不起来）
现在：venus 枚举通过 (api 1.4.307)、PanVK 正常、SHM 资源能建、
      只差「blob 资源创建请求没到宿主」这一环
```
"""

with io.open(DOC, "w", encoding="utf-8", newline="\n") as f:
    f.write(head + tail)

print("doc fixed, lines =", (head + tail).count("\n") + 1)

# 删掉 shell 弄出来的垃圾文件
junk = r"C:\Users\citie\xaga-windows-arm64-kvm\ok=1"
if os.path.exists(junk):
    os.remove(junk)
    print("removed junk file ok=1")
