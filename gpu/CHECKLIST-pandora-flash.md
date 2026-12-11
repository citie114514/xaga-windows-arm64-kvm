# Pandora 内核包：刷入前提与回退基线核查清单

> 配套 [`FINDING-pandora-kernel-package.md`](FINDING-pandora-kernel-package.md)。
> **在动任何内核之前，先按这份清单核实。** 任何一项不满足，刷入会中止或变砖。

---

## 1. 刷机包自身的硬性检查（会主动 abort）

从 `anykernel.sh` 逐条读出来的：

### 1.1 必须在正常系统里刷，不能在 recovery 里刷

```sh
is_recovery() {
    pgrep zygote && return 1 || return 0
}
...
is_recovery && abort "Wrong boot mode!"
```

**必须开机进系统后刷**（通过 Magisk/KernelSU/APatch 的模块安装功能）。
TWRP 里刷会直接中止。

### 1.2 MTK 机型要求 HyperOS 2.0+

```sh
else
    # detect OS version for MTK
    if { [ -d "/mi_ext" ] || [ -d "/dev/mi_display" ]; } &&
        [ "$(getprop ro.mi.os.version.code)" -lt "2" ]; then
        abort "You should upgrade system to Xiaomi HyperOS 2.0+!"
    fi
fi
```

xaga 是 MTK，所以要检查 `ro.mi.os.version.code >= 2`。

### 1.3 内核版本必须 ≥ 5.10.198

```sh
check_linux_version() {
    version_good=$(uname -r | awk '{
      split($0, version, /[.-]/);
      if (version[1] != 5) print "N";
      else if (version[2] != 10) print "N";
      else if (version[3] < 198) print "N";
      else print "Y";
```

设备是 5.10.247，满足。

### 1.4 不能有 `/my_product`

```sh
if [ -d "/my_product" ] || [ -d "/mnt/vendor/my_product" ]; then
    ui_print "You had better to use official kernel!"
    sleep 5
    abort "You had better to use official kernel!"
fi
```

有 `/my_product` 说明是官方内核（小米的 product 分区挂载点），会拒绝刷。

### 1.5 必须有 root 方案之一

```sh
if [ -n "$(which magisk)" ]; then
    MAGISK_VERCODE="$(magisk -V)"
    [ "$MAGISK_VERCODE" -lt 28100 ] && abort "Magisk version too low"
elif [ -f "/data/adb/ksud" ]; then
    KSU_VERCODE=...
    [ "$KSU_VERCODE" -lt 12081 ] && abort "KernelSU version too low"
elif [ -f "/data/adb/apd" ]; then
    APATCH_VER=...
    [ "$APATCH_VER" -lt 11039 ] && abort "APatch version too low"
else
    abort "No module system not found"
fi
```

**三者之一，且有版本下限：**

| 方案 | 最低版本 |
|---|---|
| Magisk | 28100 |
| KernelSU | 12081 |
| APatch | 11039 |

本项目之前为了 KVM 已经 root 过，需要确认当前用的是哪个、版本够不够。

### 1.6 会顺带装 magisk.zip

```sh
print_output "magisk --install-module $AKHOME/magisk.zip"
```

刷内核的同时会安装包内的 `magisk.zip` 模块。
如果已经 root，注意这可能改变现有 root 方案。

---

## 2. 核查命令清单（设备连上后逐条跑）

```sh
# 1) 当前内核版本
adb shell su -c 'uname -r'
# 期望：5.10.247-android12-9-Pandora-26w08d（已是这个版本）

# 2) HyperOS 版本
adb shell getprop ro.mi.os.version.code
# 期望：>= 2

# 3) 是否有 /my_product
adb shell 'ls -d /my_product /mnt/vendor/my_product 2>/dev/null'
# 期望：空（不存在）

# 4) 当前 root 方案与版本
adb shell su -c 'magisk -V 2>/dev/null || /data/adb/ksud -V 2>/dev/null || /data/adb/apd -V 2>/dev/null'
# 期望：满足上面的版本下限

# 5) boot 分区位置
adb shell su -c 'ls -la /dev/block/by-name/boot'
# 期望：存在（AnyKernel3 要往这里写）

# 6) 是否 A/B 设备
adb shell getprop ro.boot.slot_suffix
# 空 = 单分区；_a/_b = A/B
```

---

## 3. 一个关键判断：这个包刷了等于没刷

**设备当前内核版本串已经是 `5.10.247-android12-9-Pandora-26w08d`**，
而这个包里的 `Image.gz` 也是同一个版本串。

所以：

- **刷这个包不会带来任何功能变化** —— 它是同一个内核
- 但它**能验证「刷内核」这个流程在本机可行** —— 这是它的真正价值

### 建议的验证顺序

1. 先确认上面 §2 的六项全部满足
2. 刷一次这个包，确认能正常开机
3. **能开机 = 回退路径已验证**
4. 之后才考虑刷自己编的内核

如果第 2 步失败，说明 AnyKernel3 流程在这台机器上不通，
那就必须另找刷入方式（fastboot flash boot 等），
**在搞清楚之前不要碰自编内核**。

---

## 4. 如果 §1.5 的 root 版本不够

需要先升级 root 方案。本项目为了 KVM 改过 tee / vendor_boot，
root 方案可能是特定版本，**升级前要确认不会破坏 KVM 的 tee 补丁**。

这一点需要查项目文档 [`../../docs/01-enable-kvm.md`](../../docs/01-enable-kvm.md)
和 [`../../docs/07-vendor-boot-swcodec.md`](../../docs/07-vendor-boot-swcodec.md)，
确认 root 方案与 KVM 补丁的关系。

---

## 5. 结论

| 项 | 状态 |
|---|---|
| 包内镜像版本与设备一致 | ✅ 已确认（`5.10.247-android12-9-Pandora-26w08d`） |
| 刷入前提是否满足 | ❓ **未核查**（设备离线） |
| 能否作为回退基线 | ❓ **需先验证刷入成功** |
| 能否改 `CONFIG_UDMABUF` | ❌ 无源码，不能 |
