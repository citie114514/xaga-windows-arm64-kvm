#!/usr/bin/env python3
"""
0013 · 跳过 KVM DEMUX/CCSIDR 寄存器写入（真正修好 KVM 起不来的问题）

重大纠正：之前 0003 认定是「SVE 缺陷」，那是**误判**。

寄存器编号 6020000000110000 解码：
    0x6  << 60  → KVM_REG_ARM64
    0x11 << 16  → KVM_REG_ARM_DEMUX        ← 不是 0x15 (KVM_REG_ARM64_SVE)
QEMU 打印的是 default 分支的裸十六进制，所以我早期看错了。

真正的机制（内核 arch/arm64/kvm/sys_regs.c）：

    static int demux_c15_set(u64 id, void __user *uaddr)
    {
        ...
        /* This is also invariant: you can't change it. */
        if (newval != get_ccsidr(val))
            return -EINVAL;              ← 撞这里
        return 0;
    }

    static u32 get_ccsidr(u32 csselr)
    {
        local_irq_disable();
        write_sysreg(csselr, csselr_el1);
        isb();
        ccsidr = read_sysreg(ccsidr_el1);   ← 在**当前核**上读
        ...
    }

CCSIDR 是缓存大小描述寄存器。KVM 要求写回的值必须精确等于
`get_ccsidr()` 当场读到的值。

MT6895 是 big.LITTLE（Cortex-A78 + A55），**大小核的缓存参数不同**。
`get_ccsidr()` 在哪个核上执行就返回哪个核的值：
  - QEMU 做特性探测时在 A78 上读到一套值 → 存进 cpreg_values
  - 写回时 ioctl 恰好调度到 A55 → 读到的值不同 → -EINVAL
  - 报错就是 Could not set register ... to 701fe01a (is 700fe01a)

解法:
    CCSIDR 本来就不可变（注释里写了 "you can't change it"），
    写回它没有任何意义。直接在 write_list_to_kvmstate 里跳过
    DEMUX 类寄存器。

    这样 KVM 就能正常起来，不需要改内核、不需要刷 boot.img。

用法:
    python3 0013-qemu-kvm-skip-ccsidr.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "target/arm/kvm.c")
MARK = "QEMU_SKIP_KVM_CCSIDR"

OLD = """        if (kvm_arm_cpreg_level(regidx) > level) {
            continue;
        }"""

NEW = """        if (kvm_arm_cpreg_level(regidx) > level) {
            continue;
        }

        /* ===== QEMU_SKIP_KVM_CCSIDR begin =====
         * KVM_REG_ARM_DEMUX（CCSIDR，缓存大小描述）是**不可变**寄存器：
         * 内核 demux_c15_set() 要求写回值精确等于 get_ccsidr() 当场读到的值，
         * 否则返回 -EINVAL。
         *
         * MT6895 是 big.LITTLE（A78 + A55），大小核缓存参数不同，而
         * get_ccsidr() 在哪个核执行就返回哪个核的值 —— QEMU 探测时在 A78
         * 读到一套，写回时调度到 A55 就必然不匹配，导致 vCPU 起不来。
         *
         * 它本来就改不了，跳过写入。
         */
        if ((regidx & KVM_REG_ARM_COPROC_MASK) == KVM_REG_ARM_DEMUX) {
            continue;
        }
        /* ===== QEMU_SKIP_KVM_CCSIDR end ===== */"""

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0
    if OLD not in src:
        print("ERROR: anchor not found")
        return 1
    src = src.replace(OLD, NEW, 1)
    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
