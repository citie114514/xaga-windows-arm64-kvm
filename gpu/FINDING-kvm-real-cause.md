# 重大纠正：KVM 起不来的真因不是 SVE，是 CCSIDR 大小核不一致

> 2026-12-09。重新核对寄存器编码后推翻了之前的结论。

---

## 我之前的误判

早期看到 QEMU 报：

```
Could not set register demuxed reg 6020000000110000 to 701fe01a (is 700fe01a)
```

我把它当成 `KVM_REG_ARM64_SVE`（因为 QEMU 源码里有
`case KVM_REG_ARM64_SVE: return kvm_print_sve_register_name(regidx);`），
于是写了 0003 补丁去绕过 SVE。**方向完全错了。**

## 正确的解码

```
6020000000110000
  0x6  << 60  →  KVM_REG_ARM64
  0x11 << 16  →  KVM_REG_ARM_DEMUX        ← 不是 0x15 (KVM_REG_ARM64_SVE)
```

`0x11` 是 `KVM_REG_ARM_DEMUX`，具体子类型是
`KVM_REG_ARM_DEMUX_ID_CCSIDR`（缓存大小描述寄存器）。

QEMU 打印的是 `kvm_print_register_name()` 的 **default 分支**
（裸十六进制），不是 SVE 分支。我看漏了这一点。

## 真正的机制

内核 `arch/arm64/kvm/sys_regs.c`：

```c
static int demux_c15_set(u64 id, void __user *uaddr)
{
    ...
    if (get_user(newval, uval))
        return -EFAULT;

    /* This is also invariant: you can't change it. */
    if (newval != get_ccsidr(val))
        return -EINVAL;              /* ← 我们撞这里 */
    return 0;
}

static u32 get_ccsidr(u32 csselr)
{
    /* Make sure noone else changes CSSELR during this! */
    local_irq_disable();
    write_sysreg(csselr, csselr_el1);
    isb();
    ccsidr = read_sysreg(ccsidr_el1);   /* ← 在**当前执行核**上读 */
    ...
}
```

KVM 要求写回的 CCSIDR 值**精确等于当场读到的值**。

**MT6895 是 big.LITTLE（Cortex-A78 ×4 + Cortex-A55 ×4），大小核缓存参数不同。**

```
QEMU 做特性探测 → 在 A78 上读 CCSIDR → 存进 cpreg_values
vCPU 初始化写回 → ioctl 恰好调度到 A55 → get_ccsidr() 返回 A55 的值
→ 不匹配 → -EINVAL → vCPU 起不来
```

这解释了为什么错误信息里 `to` 和 `is` 只差一位（701fe01a vs 700fe01a）——
不是随机错误，是两套真实但不同的缓存参数。

## 修法：QEMU 侧跳过写入

CCSIDR 本来**不可变**（内核注释明说 "you can't change it"），
写回它毫无意义。

0013 补丁在 `write_list_to_kvmstate()` 里跳过 DEMUX 类寄存器：

```c
if ((regidx & KVM_REG_ARM_COPROC_MASK) == KVM_REG_ARM_DEMUX) {
    continue;
}
```

**这意味着不需要改内核、不需要刷 boot.img、不需要解锁任何东西。**

---

## 这改变了整个 KVM 策略

之前以为必须自己编内核，所以要评估：

### MTK 内核开源情况（调研结果）

| 仓库 | 说明 |
|---|---|
| [ferstar/xiaomi_xaga_kernel](https://github.com/ferstar/xiaomi_xaga_kernel) | 54 star，xaga 系最活跃，`mglru` 分支 |
| [XagaForge/android_kernel_xiaomi_mt6895](https://github.com/XagaForge/android_kernel_xiaomi_mt6895) | 19 star，MT6895 家族 |
| [xiaomi-mediatek-devs/android_kernel_xiaomi_mt6895](https://github.com/xiaomi-mediatek-devs/android_kernel_xiaomi_mt6895) | lineage-22.2 分支 |
| [ENGRahsepar/ESK-Kernel-Reborn-Releases](https://github.com/ENGRahsepar/ESK-Kernel-Reborn-Releases) | ESK Reborn，5.10.274，xaga 系 |
| [OnePlusOSS/android_kernel_5.10_oneplus_mt6895](https://github.com/OnePlusOSS/android_kernel_5.10_oneplus_mt6895) | 一加 MT6895（同芯片参考） |

**结论：内核源码是齐的，可以编。**

### GKI 的情况

MT6895 用的是 **GKI 2.0**（kernel 5.10），但：

- GKI 只提供通用核心，**厂商模块在 vendor_boot 里单独打包**
- 直接刷一个通用 GKI 内核 → 厂商模块版本不匹配 → 开不了机
- 必须用**配套的 vendor 模块 + GKI 内核**成对替换

所以「拿一个现成 GKI 内核刷进去」这条路不通。
要么用设备专属源码（上面那几个仓库）整包编，要么不动内核。

### 但现在可能根本不用编内核

0013 是 QEMU 侧补丁。如果它真的修好了 CCSIDR 问题，
KVM 就能直接在**原厂内核**上跑起来 —— 不用碰 boot.img，
没有变砖风险。

---

## 待验证

QEMU 已重编（含 0013），但设备从 2026-12-09 02:20 起完全离线，
还没跑过验证。

设备恢复后第一件事：

```bash
# 用 KVM 而不是 TCG 启动
/data/local/tmp/qemu-a64/qemu-system-aarch64 \
  -accel kvm -machine virt -cpu host -m 1024 \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M \
  -display egl-headless,gl=on ...
```

如果 CCSIDR 不再是问题，vCPU 应该能正常起来。

---

## 补丁状态

| 编号 | 作用 | 状态 |
|---|---|---|
| 0003 | 绕过「SVE」 | ❌ **误判，实际不需要** |
| **0013** | **跳过 CCSIDR 写入** | ⏳ 已编入 QEMU，待验证 |

0003 保留但环境变量默认不启用，不影响。
