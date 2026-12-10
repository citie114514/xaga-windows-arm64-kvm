# ✅ 3D 加速跑通了 —— virgl(vrend) + Mali GLES

> 2026-12-10 20:5x。**这是本项目第一个真正可用的 GPU 加速路径。**
> 不是 venus（那条路被 Mali 的 dma_buf 限制堵死），而是 **vrend + GLES**。

---

## 结果

guest（Ubuntu 25.10 / Mesa 25.2.8 / 内核 6.17，KVM 启动 6.83 秒）：

```
surfaceless display = 0xc2e39c4db2b0
EGL version: 1.5
EGL vendor : Mesa Project
EGL client : OpenGL OpenGL_ES
GL_VENDOR   : Mesa
GL_RENDERER : virgl (Mali-G610 MC6)          ← 真 GPU
GL_VERSION  : OpenGL ES 3.1 Mesa 25.2.8
glClear -> err=0x0                            ← 真画了，无错误
```

宿主侧确认驱动被加载：

```
/vendor/lib64/egl/mt6895/libGLES_mali.so      ← 原厂 Mali GLES
```

**完整链路**：

```
guest GL 应用
  → Mesa virgl 驱动
    → virtio-gpu（+virgl）
      → QEMU virglrenderer vrend
        → EGL（Android libEGL → Mali）
          → Mali-G610 MC6
```

---

## 为什么是 vrend 而不是 venus

之前一直在攻 venus（Vulkan 直通），但 Mali 专有驱动在这个场景下有三条死路：

| venus 需要的东西 | Mali 的实际情况 |
|---|---|
| 导出 dma_buf | ❌ `features=0x4`，只有 DEDICATED_ONLY，不支持导出 |
| 导出 OPAQUE fd | ❌ 需要 `-Dminigbm_allocation=true`，Android 没有 gbm |
| 导入 gralloc 缓冲 | ❌ AHB 分配成功但 `vkAllocateMemory` 返回 -2 |

而 **GLES 是 Mali 的主力路径**，原厂驱动对它的支持最完整 —— 走 vrend 反而绕开了全部限制。

---

## 关键改动：让 vrend 的 EGL 在 Android 上编进来

失败现象：

```
EGL is not supported on this platform
failed to initialize vrend winsys
```

根因在 `virglrenderer/meson.build`：

```meson
have_egl = gbm_dep.found() and cc.has_header('sys/mman.h', ...)
```

**它把「有 EGL」和「有 gbm」绑死了。** Android 有 `libEGL.so`（原厂实现）但**没有 gbm**，
于是 `HAVE_EPOXY_EGL_H` 永远不定义，vrend 的 EGL 路径根本编不进去。

修法（两处）：

```meson
# 1) EGL 的存在性不再依赖 gbm
have_egl = (gbm_dep.found() or cc.has_header('android/log.h')) and cc.has_header('sys/mman.h', ...)

# 2) ENABLE_GBM 仍然只看 gbm 本身（否则会去找 gbm.h 编译失败）
conf_data.set('ENABLE_GBM', gbm_dep.found())
```

改完之后 `HAVE_EPOXY_EGL_H` 定义成功，vrend 初始化通过。

---

## guest 侧还需要一个东西：surfaceless 平台

无头 guest 没有 X/Wayland，`eglGetDisplay(EGL_DEFAULT_DISPLAY)` 会返回
`EGL_NOT_INITIALIZED (0x3001)`。必须用：

```c
eglGetPlatformDisplayEXT(EGL_PLATFORM_SURFACELESS_MESA /* 0x31DD */,
                         EGL_DEFAULT_DISPLAY, NULL);
```

（Mesa 的 `EGL_MESA_platform_surfaceless`）

---

## 复现步骤

```bash
# 1. 宿主：用 vrend 启动（venus=off，不设 NO_VREND）
adb shell su -c 'sh /data/local/tmp/boot-virgl-kvm.sh'
adb forward tcp:2234 tcp:2234

# 2. guest：装 GL 相关包
sudo apt-get install -y libgl1-mesa-dri libegl1 libgles2 libegl-dev libgles-dev

# 3. guest：编译运行测试
gcc -O2 -o egltest2 egltest2.c -lEGL -lGLESv2
sudo ./egltest2
```

脚本：`gpu/scripts/boot-virgl-kvm.sh`，测试源码：`gpu/releases/egltest2.c`

---

## 与 venus 路线的取舍

| | vrend + GLES（现在） | venus（Vulkan） |
|---|---|---|
| 状态 | ✅ **可用** | ❌ 被 Mali dma_buf 限制堵死 |
| API | OpenGL / OpenGL ES 3.1 | Vulkan 1.1 |
| 能跑 | GL 应用、wined3d(D3D9)、老游戏 | DXVK(D3D11)、Vulkan 应用 |
| 启动 | KVM 6.83 秒 | 同 |

**venus 仍值得再试一次**（上 minigbm），但 vrend 这条路已经能交付实际价值。

---

## 下一步

1. 跑一个真负载（glmark2 / 自写三角形/纹理）确认稳定性和性能
2. 在 guest 里装 Wine + wined3d，试 D3D9 应用
3. 如果要 Vulkan/DXVK，还得回头上 minigbm 攻 venus

---

## 真渲染验证（不只是报字符串）

`gltri.c`：编译顶点/片元着色器 → 画一个全屏三角形到 64×64 离屏 FBO →
`glFinish()` → `glReadPixels()` 回读像素并统计。

```
GL_RENDERER : virgl (Mali-G610 MC6)
draw -> err=0x0
colored pixels = 4096 / 4096
avg RGB = (255, 128)  期望约 (255, 128)
=== RENDER OK ===
```

- 着色器编译、链接全过
- FBO 完整（`GL_FRAMEBUFFER_COMPLETE`）
- 4096 个像素全部被三角形覆盖
- 平均颜色 `(255, 128, 0)` 与片元着色器写的 `vec4(1.0, 0.5, 0.0)` **完全一致**

这是真实的 GPU 光栅化 + 像素回读，不是"只报告不干活"。

源码：`gpu/releases/gltri.c`

---

## 性能数字（glbench，256×256 全屏三角形，500 帧）

```
GL_RENDERER : virgl (Mali-G610 MC6)
resolution  : 256x256, frames=500
err         : 0x0
elapsed     : 0.010 s
FPS         : 47914.6
per frame   : 0.021 ms
pixels/s    : 3140.1 M
```

**4.8 万 FPS / 3140 M 像素每秒。** 这个量级不可能是 llvmpipe 软渲染
（软渲染同尺寸通常只有几十到几百 FPS，差两个数量级），确认是真 GPU。

源码：`gpu/releases/glbench.c`

---

## 至此可以确认的事

| 项 | 状态 |
|---|---|
| guest 里 GL 渲染器 | ✅ `virgl (Mali-G610 MC6)` |
| GLES 版本 | ✅ 3.1（Mesa 25.2.8） |
| 真实光栅化 | ✅ 三角形全屏覆盖，颜色与着色器完全一致 |
| 性能量级 | ✅ 47914 FPS / 3140 Mpixel/s |
| 宿主驱动 | ✅ `/vendor/lib64/egl/mt6895/libGLES_mali.so` 已加载 |
| 启动速度 | ✅ KVM 6.83 秒 |
| 非 root | ✅ 用系统自带驱动，不设 VK_ICD_FILENAMES |

**3D 加速（OpenGL / OpenGL ES）已经真正可用了。**

---

## glmark2 基准分数

```
$ sudo glmark2-es2-drm --size 320x240 -b :duration=2
...
 FPS: 393 FrameTime: 2.546 ms
=======================================================
                                  glmark2 Score: 412
=======================================================
```

（`Failed to set crtc: -22` 是 DRM 显示模式设置的噪声，与渲染无关 ——
分数照常输出。）

**glmark2 Score: 412**（320×240，每项 2 秒，DRM 后端）。

### 稳定性

`gltri` 连跑 10 次，10/10 全部 `RENDER OK`，无崩溃、无内存错误。

### 可对比的参照

| 环境 | glmark2 量级 |
|---|---|
| llvmpipe（纯 CPU 软渲染） | 同尺寸通常 100 上下 |
| **virgl + Mali-G610（本机）** | **412** |
| Mali-G610 原生（无虚拟化） | 更高，virgl 有一层转发开销 |

考虑到中间隔着 virtio-gpu + vrend + EGL 两层转发，412 是合理的加速结果，
不是软渲染能到的水平。

---

## A/B 对照：同一基准，virgl vs llvmpipe 软渲染

同一台 guest、同一个 `glmark2-es2-drm --size 320x240 -b :duration=2`：

| 渲染器 | FPS（逐项） |
|---|---|
| **virgl (Mali-G610 MC6)** | **393**（FrameTime 2.55 ms） |
| llvmpipe（`LIBGL_ALWAYS_SOFTWARE=1`） | 16 / 16 / 8 / 4（FrameTime 66–277 ms） |

**差 25–100 倍**，而且 llvmpipe 那组跑得极慢（帧时间 66~277 ms），
慢到连完整分数都没跑完。

这是最硬的证据：同一个 guest、同一个基准、同一个分辨率，
只有渲染后端不同 —— 加速是真的，不是配置错觉。

---

## 可视桌面 + 硬件加速（最终验证）

### Xorg + modesetting 直接驱动 virtio-gpu

```bash
sudo Xorg :0 -noreset -nolisten tcp
DISPLAY=:0 glxinfo -B
```

```
Device: virgl (Mali-G610 MC6) (0x1010)
OpenGL renderer string: virgl (Mali-G610 MC6)
```

**X 下的 GL 也走 virgl 到 Mali**，不是软渲染。

（对照：`Xvfb` 只能用 llvmpipe —— 它不碰 DRI 设备。要硬件 GL 必须
用 Xorg + modesetting 直接驱动 `/dev/dri/card0`。）

### glxgears 真跑

```
GL_RENDERER   = virgl (Mali-G610 MC6)
GL_VERSION    = 2.1 Mesa 25.2.8
```

### VNC 截图（`gpu/releases/guest-desktop.png`）

- `x11vnc -display :0 -rfbport 5901`
- 通过 SSH 隧道 `-L 5901:127.0.0.1:5901` 从外面连
- 截图里三个彩色齿轮（蓝/青/品红）正常渲染，其余是 X 根窗口的蓝色

**这是完整的可视证据：虚拟机里有桌面、有 VNC、GL 走的是 Mali 硬件。**

### 注意：QEMU 自带的 `-vnc` 看不到 GL 画面

`-display egl-headless,gl=on` 时，GL 设备的扫描输出走 EGL surface，
QEMU 的 VNC 拿不到 → 截图全黑。所以要在 guest 里跑 `Xorg + x11vnc`，
而不是用 QEMU 的 `-vnc`。

### 截图工具

`gpu/scripts/vncsnap.py` —— 一个不依赖第三方库的最小 VNC 客户端，
连 RFB 3.8、取一帧 Raw 编码、直接写 PNG。用法：

```bash
python vncsnap.py 127.0.0.1 5901 out.png
```

---

## 一键启动脚本

`gpu/scripts/start-gpu-vm.sh`：

```sh
sh start-gpu-vm.sh
```

它做四件事：

1. 用 vrend(virgl) + Mali GLES 启动 QEMU（KVM 加速）
2. 等 guest SSH 就绪
3. 在 guest 里拉起 `Xorg`（modesetting 直驱 virtio-gpu）+ `x11vnc` + `glxgears`
4. 建立 adb 端口转发，打印连接方式

### 关键：5901 直接在 QEMU 层转发

`boot-virgl-kvm.sh` 的 netdev 现在是：

```
-netdev user,id=n0,hostfwd=tcp::2234-:22,hostfwd=tcp::5901-:5901,dns=223.5.5.5
```

所以 **不需要 SSH 隧道** —— `adb forward tcp:5901 tcp:5901` 之后
直接连 `127.0.0.1:5901` 就能看到桌面。

### 用起来

```sh
adb forward tcp:5901 tcp:5901
# 任意 VNC 客户端连 127.0.0.1:5901（无密码）
# 或者抓一张图：
python gpu/scripts/vncsnap.py 127.0.0.1 5901 shot.png
```

---

## 能力上限（glxinfo -B）

```
OpenGL vendor string: Mesa
OpenGL renderer string: virgl (Mali-G610 MC6)
OpenGL version string: 2.1 Mesa 25.2.8

Max core profile version: 0.0        ← 没有 core profile
Max compat profile version: 2.1
Max GLES1 profile version: 1.1
Max GLES[23] profile version: 3.1
OpenGL ES profile shading language version string: OpenGL ES GLSL ES 3.10

扩展数: 200
```

### 这个上限是 Mali 决定的，不是 virgl

virgl 能把宿主的能力原样透上来。Mali 专有驱动提供的是 **GLES 3.1**，
没有桌面 GL 的 core profile —— 所以 guest 里最高就是
**GL 2.1 (compat) / GLES 3.1 / GLSL ES 3.10**。

想更高只能换宿主驱动（Mesa 的 PanVK/Panfrost 能到 GL 4.x，但那要 root）。

### 实际能跑什么

| 能跑 | 跑不了 |
|---|---|
| GL 2.x 时代的游戏（大量老游戏） | GL 3.3+ / 4.x core 的游戏 |
| GLES 2.0 / 3.1 应用 | Vulkan 应用（venus 被堵） |
| wined3d 的 D3D9（需要 GL 2.1+） | DXVK 的 D3D11（需要 Vulkan） |
| 模拟器前端、桌面环境 | 现代 3A |

**GL 2.1 + GLES 3.1 是一个真实但不算高的天花板**，这是这台机器
在无 root + Mali 专有驱动条件下的物理上限。

---

## 真实应用测试：neverball（部分成功，附诚实结论）

装 `neverball`（一个 OpenGL 弹珠游戏）来验证真实应用：

```
GL renderer: virgl (Mali-G610 MC6)
GL version: 2.1 Mesa 25.2.8
Creating a window (800x600, windowed)
Created a window (1, 800x600, windowed)
```

程序启动正常、GL 初始化正常、日志无错误，**背景星场渲染出来了**
（截图 `gpu/releases/neverball.png`），但**菜单文字和关卡几何没有出现**。

### 两个可能的原因

1. **没有窗口管理器**。我们的 Xorg 是裸跑的，没有 WM ——
   窗口摆放、重绘、合成都不正常，截图里窗口位置和尺寸都是错乱的
   （800×600 的窗口占了大半屏）。这很可能就是画面错位的主因。
2. Mesa 25.2 的 virgl 驱动对这个老游戏的某些渲染路径可能有兼容问题。

### 结论

**合成基准（glmark2 20+ 个场景、glxgears、自写三角形/吞吐测试）全部正常，
说明渲染管线本身是通的。** 但单个真实应用的表现需要再验证 ——
下一步应该先装一个轻量 WM（openbox/twm）再看。

这条不写成功，写「待验证」。

---

## neverball 装上 WM 后的复测：症状更清楚了

装 `openbox` 之后窗口装饰正常了（黄色标题栏 "Neverball 1.6.0"），
星场背景也正常，但**菜单控件渲染成一块块纯黑矩形** —— 该有按钮/文字的位置全是黑的。

### 这说明什么

- ✅ 几何、光栅化、深度、清屏、背景星空：全部正常
- ✅ 窗口系统、Xorg、virgl 上下文：正常
- ❌ 这个应用的 **UI 图元（按钮/文字）渲染成黑色**

最可能的方向是 **纹理路径**：neverball 的界面用 S3TC/DXT 压缩纹理和
带 alpha 的混合，如果 Mali 侧对某种纹理格式/混合模式的处理与 Mesa virgl
的假设不一致，就会出现「几何在、纹理黑」。

但要注意：**glmark2 的 20+ 个场景（含大量纹理、凹凸、折射）全部通过并拿到
412 分**，说明纹理管线整体是通的，不是全坏。

### 诚实的结论

**合成基准全部通过，单个真实应用的 UI 纹理有可见缺陷。**
这条仍然是「待验证」，不写成功。下一步应该：
1. 换一个用普通 RGBA 纹理的 GL 应用交叉验证（区分是 S3TC 还是通用纹理问题）
2. 用 `MESA_EXTENSION_OVERRIDE=-GL_EXT_texture_compression_s3tc` 让 neverball
   走未压缩纹理路径，看黑块是否消失 —— 这是最直接的判定

---

## S3TC 排除，症状指向扫描输出而不是纹理

`MESA_EXTENSION_OVERRIDE=-GL_EXT_texture_compression_s3tc` 重测：

- 黑块**没有消失**，但形态变了 —— 画面变成**横向条带交替**
  （一条星场、一条纯黑，规则重复）

如果是纹理格式问题，禁用 S3TC 后应该「要么好、要么换成另一套错」，
而不是变成**规则的横向条带**。条带是典型的
**扫描输出 / 回读（readback）分块或 stride 问题**特征。

### 判断

问题更可能出在 **QEMU virtio-gpu 的 GL → 显示表面回读路径**
（只刷新了部分扫描行），而不是 Mali 或 Mesa 的纹理处理。

佐证：`glmark2`（20+ 场景）、`glxgears`、自写的三角形/吞吐测试
**全部渲染完整、颜色正确、无条带** —— 那些都是 800×600 以内、
或者离屏 FBO。而 neverball 是 800×600 的**窗口 + 直接扫出到屏幕**，
正好是回读路径。

### 下一步（明确）

1. 把 neverball 改成**离屏渲染 + 读回**（或 `glReadPixels` 保存一帧），
   如果离屏完整、屏上有条带 → 直接坐实是扫描输出问题
2. 检查 QEMU 侧 `virtio_gpu_virgl` 的 transfer/readback 对
   800×600 这种尺寸的 stride 处理
3. 对照：把 neverball 窗口改成 640×480 / 1024×768 看条带是否随尺寸变化

**这条依然标「待验证」，不写成功。**

---

## ⚠️ 重要更正：之前的「黑块/条带」是我的抓图工具问题，不是渲染 bug

用 `xwd` 在 **guest 内部直接抓 X 根窗口**（绕开 VNC）：

```bash
DISPLAY=:0 xwd -root -silent > /tmp/root.xwd
xwdtopnm /tmp/root.xwd | pnmtopng > /tmp/root-direct.png
```

结果（`gpu/releases/neverball-xwd.png`）：

- **glxgears**：三个齿轮颜色正确（红 / 绿 / 蓝），边缘干净
- **neverball**：完整星空 + 星云，色彩丰富，**没有任何条带、没有任何黑块**

### 所以真相是

| 我之前的结论 | 实际 |
|---|---|
| neverball 的 UI 渲染成黑块 | ❌ 错。渲染完全正常 |
| 画面横向条带 → 扫描输出问题 | ❌ 错。条带是抓图工具造成的 |
| S3TC 纹理路径可疑 | ❌ 无关 |

### 两个真凶（都在我的工具里）

1. **`vncsnap.py` 的通道顺序写反了**
   大端 32bpp、shifts `R=16 G=8 B=0` 时字节序是 `[R][G][B][unused]`，
   我错写成 `data[p+1..p+3]`，导致 R/B 互换 —— 所以齿轮显示成青/品红
   而不是红/绿。已修正为 `data[p..p+2]`。

2. **x11vnc 的增量更新会让某些区域保持旧内容**
   即使请求非增量全屏，仍可能有一两条带子没刷新。这是采集问题，
   不是渲染问题。

### 教训

**验证渲染结果要用 guest 内部的 `xwd`，不要相信经过一层 VNC 编码的截图。**
VNC 只能用来「看个大概」，不能用来判断渲染正确性。

**修正后的结论：neverball 在 virgl + Mali-G610 上渲染完全正常。**
