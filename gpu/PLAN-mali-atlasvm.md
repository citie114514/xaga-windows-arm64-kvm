# 方案：Mali 版 GPU 加速虚拟机（对标 AtlasVM）

> 2026-12-09。基于逆向 AtlasVM + 我们已打通的 venus 链路。

---

## 一句话

**Windows 11 ARM64 guest + viogpu3d(Venus) + 我们的 QEMU/PanVK 栈 + AtlasVM 的 TCG 调优。**
如果 0013 让 KVM 通了，CPU 还能跑到原生速度。

---

## 为什么这个组合可行（关键情报）

### ① Windows 侧已经有 Venus 驱动了

| 组件 | 仓库 | 作用 |
|---|---|---|
| `viogpu3d.sys` | [utmapp/viogpu-wddm](https://github.com/utmapp/viogpu-wddm) | WDDM 内核驱动，绑定 `PCI\VEN_1AF4&DEV_1050` |
| `neptune_umd.dll` | [utmapp/mesa](https://github.com/utmapp/mesa) | Neptune：D3D9/10/11 → Vulkan 的 UMD |
| `vulkan_virtio.dll` | 同上 | Venus Vulkan ICD |

构建脚本 [utmapp/build-viogpu3d](https://github.com/utmapp/build-viogpu3d) 支持
**x86 / x64 / arm64 / arm64ec / arm64x**，Win10/Win11 都能编。

### ② 有预编译的 ARM64 包（省掉 WDK）

- [milesbuckton/kvm-guest-drivers-windows](https://github.com/milesbuckton/kvm-guest-drivers-windows)
  —— 描述里明确写了 "Win11 ARM64 viogpu3d (Yttrium/Venus and Neptune) + Mesa UMD builds"
- [arehnman/yttrium-virtio-gpu/releases](https://github.com/arehnman/yttrium-virtio-gpu/releases)
  —— 有 `viogpu3d-2026-06-04` 这类发布包

### ③ PR #1753 已经验证过这条路

[virtio-win#1753](https://github.com/virtio-win/kvm-guest-drivers-windows/pull/1753)
是 WDDM 2.0 的 Venus 渲染驱动，作者原话：

> Tested only in **Windows 11 ARM64 guests** ... with **Venus via virglrenderer**
> ... desktop and DWM on Venus, D3D11 and D3D12 windows presenting,
> D3D9 through D3D9On12

**和我们的栈完全一致**（Windows ARM64 + virglrenderer + venus）。

---

## 架构

```
Android App（UI + 显示合成）
   │  dbus 显示后端（照抄 AtlasVM 的方案）
   ▼
QEMU aarch64（我们的构建）
   │  -accel kvm（0013 修好后）或 tcg
   │  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M
   ▼
virglrenderer proxy → virgl_render_server → vkr_renderer
   ▼
PanVK（libvulkan_panfrost.so）
   ▼
/dev/mali0 → Mali-G610 MC6
```

guest 内部：

```
D3D11 应用
  ▼ Neptune UMD（neptune_umd.dll）
Vulkan
  ▼ Venus ICD（vulkan_virtio.dll）
virtio-gpu 驱动（viogpu3d.sys）
  ▼ 3D 命令流
（回到上面的 QEMU）
```

---

## 组件清单与状态

| 组件 | 来源 | 状态 |
|---|---|---|
| QEMU aarch64 | 我们的构建 | ✅ 有 |
| venus 补丁 0002/0004/0005/0006/0009/0011 | 本仓库 patches/ | ✅ 已验证 |
| KVM CCSIDR 修复 0013 | 本仓库 patches/ | ⏳ 待设备验证 |
| PanVK | zenithblue-oss/panvk-kbase-android | ✅ 41/41 通过 |
| TCG 调优参数 | AtlasVM 逆向 | ✅ 已知 |
| Windows 11 ARM64 镜像 | 需下载 | ⏳ |
| viogpu3d ARM64 驱动 | milesbuckton / yttrium releases | ⏳ 需取包 |
| dbus 显示后端 | AtlasVM 方案 | ⏳ 需实现 |

---

## 相比 AtlasVM 的三个差异

| | AtlasVM | 我们 |
|---|---|---|
| guest | x86 Windows | **ARM64 Windows** |
| CPU | TCG 纯模拟 | **KVM（0013 通了就是原生）** |
| GPU | Turnip（Adreno） | **PanVK（Mali）** |
| D3D | DXVK（guest 侧） | **Neptune UMD（D3D→Vulkan）** |

**最大的价值**：ARM64 Windows guest 在 ARM64 宿主上，KVM 一通就是
**接近原生速度**。AtlasVM 的 x86 guest 永远受 TCG 拖累。

---

## 实施顺序

### 第 0 步：验证 0013（阻塞中）

设备离线。恢复后第一件事：用 KVM 起一个最小 guest，看 vCPU 能否初始化。
通了 → CPU 原生速度，整个方案价值翻倍。

### 第 1 步：拿 Windows ARM64 镜像 + 驱动

1. 下载 Windows 11 ARM64 ISO（微软官方有 ARM64 版）
2. 从 yttrium releases 或 milesbuckton 仓库取 viogpu3d ARM64 包
3. 装驱动（需要测试签名模式 `bcdedit /set testsigning on`）

### 第 2 步：QEMU 侧接上 TCG 调优

AtlasVM 的参数直接搬：

```
-accel tcg,thread=multi,split-wx=off,tb-size=256
```

外加他们的 `-drive cache=unsafe`。

`tlb-initial-entries` 需要打补丁（QEMU 上游没有），约 30 行，
设计见 `FINDING-atlasvm-tcg.md`。

### 第 3 步：显示后端

AtlasVM 用 `-display dbus,addr=<socket>` + 自带 `dbus-daemon-android`
把画面转给 App。这条路要移植：

- 需要交叉编译 dbus（Android）
- App 侧实现 dbus 显示消费端

**简化替代**：先用 `-display egl-headless` + VNC 验证 GPU，
显示体验后做。

### 第 4 步：打包成 App

把 QEMU + 依赖 + PanVK + 驱动包打进 APK，
照 AtlasVM 的结构（`assets/qemu-arm64-static.zip` + `lib/`）。

---

## 风险与未知

| 风险 | 说明 |
|---|---|
| viogpu3d 稳定性 | PR #1753 自己写着 "not tested on QEMU yet"，我们正是 QEMU |
| Windows ARM64 激活/镜像 | 需要合法镜像，体积大（5-8GB） |
| 性能 | TCG 下 Windows ARM64 启动可能要 10+ 分钟；KVM 才有实用价值 |
| dbus 显示移植 | 工作量大，可先用 VNC 过渡 |

---

## 我的建议

**先做第 0 步（0013 验证）**，因为：

1. 它是零风险的 QEMU 补丁，不需要刷任何东西
2. 结果直接决定这个方案值不值得做
   - KVM 通了 → ARM64 Windows 原生速度 + GPU，这是**别人没做过的东西**
   - KVM 不通 → 退回 TCG，那和 AtlasVM 一个水平，只是换了 GPU

其他步骤都要下载大镜像、编译驱动、写 App，投入很大。
先花十分钟验证 0013，再决定要不要投入。
