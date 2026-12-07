#!/usr/bin/env python3
"""
0003 · QEMU 在 MediaTek KVM 上跳过 SVE 寄存器写入

问题:
    xaga（MT6895）的 /proc/cpuinfo 明确没有 SVE:
        Features : fp asimd evtstrm aes pmull sha1 sha2 crc32 atomics fphp ...

    但 MediaTek 内核的 KVM 实现通过 KVM_REG_ARM64_SVE_VLS 报告了 SVE 支持，
    于是 QEMU 走 target/arm/kvm.c 的这条分支：

        if (cpu_isar_feature(aa64_sve, cpu)) {
            ret = kvm_arch_put_sve(cs, cpu->sve_max_vq, true);   // 失败
        } else {
            ret = kvm_arch_put_fpsimd(cs);                        // 应该走这里
        }

    写入失败，报：
        Could not set register demuxed reg 6020000000110000 to 701fe01a (is 700fe01a)
        Failed to put registers after init: Invalid argument

    `-cpu host,sve=off` 无效——sve=off 只影响 QEMU 侧的 ID 寄存器，
    但 cpu_isar_feature(aa64_sve) 读的是从 KVM 拿到的 vq 支持位图，
    那个位图没有被 sve=off 清掉。

解法:
    在 kvm_arm_get_host_cpu_features 里，用 QEMU_ANDROID_NO_SVE=1 清掉
    arm_host_cpu_features.isar 的 ID_AA64PFR0.SVE 位。
    这样 cpu_isar_feature(aa64_sve) 为 false，走 fpsimd 路径。

    为什么不改 sve_vq.supported：那样会让 "sve" 属性变成 stub
    （prop_add_stub_bool），-cpu host,sve=off 反而失效。

    保留开关而不是无条件禁用，因为其他设备（真支持 SVE 的）还需要它。

用法:
    python3 0003-qemu-android-kvm-sve-off.patch.py <qemu 源码根>
    运行 QEMU 时: QEMU_ANDROID_NO_SVE=1 ./qemu-system-aarch64 ...
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "target/arm/kvm.c")

MARK = "QEMU_ANDROID_NO_SVE"

PATCH_BODY = r'''    /* ===== QEMU_ANDROID_NO_SVE begin =====
     * 有些设备的 KVM 报告 SVE 支持但硬件没有（实测 xaga/MT6895：
     * /proc/cpuinfo 的 Features 里无 sve，但 KVM 的 ID 寄存器报了 SVE）。
     *
     * 那样 QEMU 会走 kvm_arch_put_sve() 并失败：
     *   Could not set register demuxed reg 6020000000110000 ...
     *   Failed to put registers after init: Invalid argument
     *
     * 注意：不能只清 sve_vq.supported —— 那会让 "sve" 属性变成 stub
     * （prop_add_stub_bool），于是 -cpu host,sve=off 反而不生效。
     * 真正决定 cpu_isar_feature(aa64_sve) 的是 isar 的 ID_AA64PFR0.SVE 位，
     * 这里直接清掉它。
     */
    if (getenv("QEMU_ANDROID_NO_SVE")) {
        const char *v = getenv("QEMU_ANDROID_NO_SVE");
        if (v && *v && strcmp(v, "0") != 0) {
            FIELD_DP64_IDREG(&arm_host_cpu_features.isar, ID_AA64PFR0, SVE, 0);
        }
    }
    /* ===== QEMU_ANDROID_NO_SVE end ===== */
'''

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0

    # 在 kvm_arm_sve_get_vls 的变量声明之后插入
    # 插在 kvm_arm_get_host_cpu_features 的 isar 赋值之后
    anchor = "    cpu->isar = arm_host_cpu_features.isar;"
    if anchor not in src:
        print("ERROR: 找不到 isar 赋值点")
        return 1
    src = src.replace(anchor, anchor + "\n" + PATCH_BODY, 1)

    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
