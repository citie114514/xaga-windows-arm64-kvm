# 路线图：两阶段目标

> 2026-12-09 确立。

---

## 第一目标（主线）：无 root 通用虚拟机 + Mali GPU

**面向所有人。** 装 APK 就能用，不需要 root，不绑定机型。

- **CPU**：QEMU TCG 软件模拟（不依赖 KVM）
- **GPU**：Mali 真加速（venus 透传 Vulkan，不是 llvmpipe 软渲染）
- **覆盖**：所有 Mali GPU 的 Android 手机
- **形态**：类似 Winlator 那样的通用虚拟机 App

### 技术要点

| 项 | 做法 |
|---|---|
| GPU 驱动 | **用系统 `libvulkan.so`**（厂商 Mali 驱动），不自带 PanVK |
| 传输 | virglrenderer venus（`NO_VIRGL`，跳过 vrend） |
| 必需环境变量 | `VN_PERF=no_fence_feedback` |
| 必需补丁 | 0001（AHB）、0014（mutex 顺序） |
| TCG 调优 | `thread=multi,split-wx=off,tb-size=N` + `cache=unsafe` |

**为什么用系统驱动**：普通 app 本来就能用 Vulkan，不需要任何特殊权限；
厂商驱动是最优版本；不用为每个机型编 PanVK。
Mesa 官方 venus 文档的已测试驱动列表里就有 "ARM Mali (Proprietary) r32p0 or later"。

### 状态（2026-12-10）

- ✅ **非 root 全链路已验证**：以 `shell`(uid=2000) 身份跑 QEMU，
  guest 里 `vulkaninfo` 拿到 `Virtio-GPU Venus (Mali-G610 MC6)`，
  `vendorID=0x13b5`，**没有设置 `VK_ICD_FILENAMES`**，不带任何自编驱动。
  见 `FINDING-noroot-stock-mali.md`。
- ⛔ **GPU 提交路径未通**：`vkCreateFence` / `vkQueueWaitIdle` 返回
  `VK_ERROR_OUT_OF_HOST_MEMORY`，venus 的 proxy socket 会变成
  `Bad file descriptor`。见 `FINDING-venus-blob-crash.md`。
  这是当前唯一阻塞「真能跑 3D 应用」的问题。

---

## 第二目标（补充）：KVM + GPU 加速

**面向能开 KVM 的机型。** 包括 xaga 和后续其他 Mali SoC。

- 前提：设备有可用 KVM（MTK 上是少数机型，新机型是 GZ）
- 收益：CPU 原生速度，而不是 TCG 模拟
- 状态：**✅ 已跑通（2026-12-10）** —— guest 启动 **7.2 秒**，venus 直通
  Mali-G610 正常。见 `FINDING-kvm-works.md`。
  补丁 0013 修的是 `KVM_REG_ARM_DEMUX`（CCSIDR）而不是 SVE，
  纯 QEMU 侧改动，**不用刷内核**。

这一目标**不阻塞第一目标**，两者共用同一套 GPU 代码：
venus → virglrenderer → Mali 这段完全一样，只有 `-accel kvm` vs `-accel tcg` 的区别。

### 已知障碍与解法

| 障碍 | 解法 | 状态 |
|---|---|---|
| KVM 起不来（CCSIDR 大小核不一致） | 0013：QEMU 跳过 DEMUX 寄存器写入 | 已编好，待验证 |
| GPU 在 KVM 下是否可用 | 0013 通了直接复用第一目标的 GPU 栈 | 待验证 |

---

## 当前进度

### 已验证 ✅

- venus 全链路打通：guest 里 `vulkaninfo` 报 `Virtio-GPU Venus (Mali-G610 MC6)`
- 完整 vulkaninfo（含设备属性、扩展、队列族）通过
- PanVK 41/41 通过
- QEMU 在 Android 上跑起来（TCG）
- TCG 参数调优（从 AtlasVM 逆向得到）

### 已知卡点 ⚠️

| 卡点 | 状态 |
|---|---|
| venus 带 fence 的 GPU 提交（`vkQueueWaitIdle` 返回 OOM） | 0012 已编，待验证 |
| `vkr_device_destroy` mutex 顺序 | **0014 已应用**，待重编验证 |
| vtest 传输的内存一致性 | 0015 待写（仅 vtest 路径需要） |
| KVM 的 CCSIDR | 0013 已编，待验证 |

### 设备状态

`192.168.31.236` 从 2026-12-09 02:20 起完全离线，以上验证全部阻塞。

---

## 两个目标的关系

```
        共用：venus → virglrenderer → 系统 libvulkan → Mali
                              │
              ┌───────────────┴───────────────┐
              ▼                               ▼
    第一目标：-accel tcg                第二目标：-accel kvm
    所有 Mali 手机                      能开 KVM 的机型
    慢但普惠                            快但小众
```

**先把第一目标做扎实**，第二目标作为增量——GPU 部分零成本复用，
只多一个 CCSIDR 补丁。

---

## 下一步

1. **设备恢复后第一件事**：验证「系统 libvulkan + venus」在 xaga 上能枚举出 Mali
   （不需要 QEMU/guest/root，十分钟出结果）
2. 重编 virglrenderer（含 0014）并重测 vkmark
3. 验证 0013（KVM）
