# ⚠️ 已推翻：这不是 SVE 问题

> **2026-12-10 更正**：`6020000000110000` 是 **`KVM_REG_ARM_DEMUX`**
> （`0x11` = `KVM_REG_ARM_DEMUX_ID_CCSIDR`），不是 `KVM_REG_ARM64_SVE`。
> 真正原因是 big.LITTLE 上 `get_ccsidr()` 读的是当前物理核，与目标
> vCPU 核的缓存参数不一致，KVM 因此返回 `-EINVAL`。
>
> 正确修法是补丁 **0013**（跳过 DEMUX 寄存器），纯 QEMU 侧改动，
> 不用刷内核。实测 KVM 已跑通（启动 7.2 秒），见 `FINDING-kvm-works.md`。
> 本文保留作为误判记录。

---

# （原判断，已推翻）MediaTek KVM 的「SVE 缺陷」阻断 QEMU 启动

> 2026-12-08 实测。当时以为这是「KVM + GPU 加速」路线的真实卡点。

---

## 现象

```
$ QEMU_ANDROID_NO_SVE=1 ./qemu-system-aarch64 -accel kvm -machine virt -cpu host -m 512 ...
qemu-system-aarch64: Could not set register demuxed reg 6020000000110000 to 701fe01a (is 700fe01a)
qemu-system-aarch64: Could not set register demuxed reg 6020000000110001 to 201fe01a (is 200fe01a)
qemu-system-aarch64: Could not set register demuxed reg 6020000000110002 to 707fe03a (is 703fe01a)
qemu-system-aarch64: Failed to put registers after reset: Invalid argument
```

`6020000000110000` 是 `KVM_REG_ARM64_SVE` 的编码（KVM 寄存器 ID 格式）。

## 硬件事实

xaga（MT6895）的 `/proc/cpuinfo` **明确没有 SVE**：

```
Features : fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp asimdhp cpuid asimdrdm lrcpc dcpop asimddp
```

没有 `sve`、`sve2`。

## 根因链

1. **内核报告了 SVE 能力**
   `kvm_check_extension(kvm_state, KVM_CAP_ARM_SVE)` 返回真，`KVM_REG_ARM64_SVE_VLS` 也能读到值。

2. **QEMU 据此请求 SVE**
   `kvm_arm_get_host_cpu_features()` 里创建 scratch vCPU 时：
   ```c
   sve_supported = kvm_check_extension(kvm_state, KVM_CAP_ARM_SVE);
   if (sve_supported)
       init.features[0] |= 1 << KVM_ARM_VCPU_SVE;
   ```

3. **vCPU init 后做 SVE finalize**
   `kvm_arch_put_registers()` 里：
   ```c
   if (cpu_isar_feature(aa64_sve, cpu)) {
       kvm_arm_sve_set_vls(cpu);
       kvm_arm_vcpu_finalize(cpu, KVM_ARM_VCPU_SVE);
   }
   ```

4. **KVM 在 reset 时尝试写 SVE 寄存器，硬件拒绝**
   `KVM_SET_ONE_REG` 返回 `EINVAL`。

## 已经试过的绕法（都无效）

| 尝试 | 结果 |
|---|---|
| `-cpu host,sve=off` | 无效。`sve_vq.supported` 非 0 时 `sve` 属性才可设，但清了 `sve_vq` 又会让它变成 stub |
| 清 `cpu->isar` 的 `ID_AA64PFR0.SVE` 位 | 无效。**实测该位本来就是 0**（`QEMU_DEBUG: SVE bit 0 -> 0`），说明 SVE 写入不来自 `cpu_isar_feature` |
| 不请求 `KVM_ARM_VCPU_SVE` | 部分有效。错误从 `after init` 变成 `after reset` —— init 阶段过了，但 reset 仍失败 |
| 跳过 `kvm_arm_sve_set_vls` + `finalize` | 同上，止步于 reset |

## 结论

**错误发生在 KVM 内核侧，不是 QEMU 侧。** QEMU 已经不请求 SVE 了，但 KVM 在 vCPU reset 时仍会写 SVE 寄存器（因为内核自己认为支持 SVE）。

QEMU 层面能改的都改了。要继续需要：

### 方案 A：改内核

给 MediaTek 的 KVM 实现打补丁，让它不报告 SVE 能力。这需要：
- 内核源码（xaga 的 5.10.247）
- 重新编译内核或用 kprobe 之类的手段
- 风险高（改内核 = 可能无法开机）

具体做法：在 `arch/arm64/kvm/sys_regs.c` 里让 `ID_AA64PFR0_EL1.SVE` 读作 0，或者让 `KVM_CAP_ARM_SVE` 返回 0。

### 方案 B：用 TCG 而不是 KVM

`-accel tcg` 完全绕开 KVM，没有 SVE 问题。代价是慢（x86 guest 尤其慢，ARM64 guest 相对可接受）。

**这条路能立刻验证 venus 链路是否真的通**，与 KVM 无关。

### 方案 C：换设备

找一台 KVM 实现正确的机器（高通平台通常更规范）。

## 附：本次已确认可用的部分

| 组件 | 状态 | 证据 |
|---|---|---|
| QEMU 11.1.2 on Android | ✅ | `QEMU emulator version 11.1.2` |
| Android EGL 初始化 | ✅ | 打了 patch 0002，`egl: not available` 已消失 |
| `venus=<bool>` 参数 | ✅ | `-device virtio-gpu-gl-pci,help` 列出 |
| venus server 运行 | ✅ | pid 稳定，socket 已建 |
| PanVK | ✅ | 41/41 |
| venus 渲染链路 | ✅ | vkCreateDevice→QueueSubmit→WaitForFences 全 0 |
| **KVM vCPU 启动** | ❌ | **SVE 缺陷，KVM 内核侧问题** |

## 下一步建议

**先用 TCG 验证 venus 端到端**（方案 B）。理由：
- 能立刻知道「QEMU → virglrenderer → venus → PanVK → Mali」这条链通不通
- 这个结论与 KVM 无关，KVM 修好后直接复用
- 如果 TCG 下 venus 也不通，说明还有别的问题，早发现好

TCG 验证通过后，再决定是否投入改内核（方案 A）。
