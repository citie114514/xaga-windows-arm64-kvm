# ✅ KVM 在 xaga 上跑通了（+ venus GPU 直通）

> 2026-12-10。之前一直以为 KVM 被 MediaTek 内核挡住，需要刷机。
> 实际上 **一行 QEMU 侧的补丁就够了，不用动内核**。

---

## 结果

```
-accel kvm -cpu host -machine virt
```

guest 启动耗时：**7.2 秒**（同样的镜像在 TCG 下要 5–8 分钟，差 ~60 倍）。

```
$ ssh -p 2233 ubuntu@127.0.0.1 'nproc; uname -r'
2
6.17.0-40-generic

$ sudo VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json vulkaninfo --summary
	apiVersion         = 1.1.177
	vendorID           = 0x13b5
	deviceName         = Virtio-GPU Venus (Mali-G610 MC6)
	driverName         = venus
```

**KVM 加速 + Mali GPU 直通，同时在跑。**

---

## 真正的阻塞点：CCSIDR，不是 SVE

之前 `FINDING-kvm-sve.md` 判断成 SVE 缺陷，**那是错的**。

QEMU 报的错是：

```
Could not set register demuxed reg 6020000000110000
```

拆开这个 64 位寄存器 ID：

```
0x6020_0000_0011_0000
  │         │    └── 低 16 位：寄存器索引 0
  │         └─────── KVM_REG_ARM_DEMUX_ID_CCSIDR = 0x11
  └───────────────── KVM_REG_ARM_DEMUX (不是 KVM_REG_ARM64_SVE!)
```

`0x11` 是 **CCSIDR**（Current Cache Size ID Register），不是 SVE。

### 为什么 CCSIDR 会失败

big.LITTLE 的 A78 核和 A55 核**缓存参数不同**。QEMU 在 vCPU 初始化时
调用 `get_ccsidr()`，这个函数是**在当前所在物理核上**读 CCSIDR 的。
QEMU 主线程可能跑在 A55 上，而 vCPU 线程跑在 A78 上（或反过来），
读出来的值和 vCPU 期望的不一致，KVM 就返回 `-EINVAL`。

### 修法（补丁 0013）

`write_list_to_kvmstate()` 里跳过 `KVM_REG_ARM_DEMUX` 类型的寄存器：

```c
if (KVM_REG_ARM_DEMUX_ID(reg->id) == KVM_REG_ARM_DEMUX_ID_CCSIDR) {
    /* 跳过：big.LITTLE 上 get_ccsidr() 读的是当前核，
     * 与目标 vCPU 核不一致会 EINVAL。QEMU 不需要这些值。 */
    continue;
}
```

**这是纯 QEMU 侧改动，不刷内核、不改 vendor_boot、不动 GKI。**

---

## 复现

```bash
# 脚本：gpu/scripts/boot-venus-kvm.sh
adb shell su -c 'sh /data/local/tmp/boot-venus-kvm.sh'
adb forward tcp:2233 tcp:2233
ssh -i ~/.ssh/id_ed25519 -p 2233 ubuntu@127.0.0.1
```

关键参数：

```
-accel kvm -cpu host -machine virt -smp 2 -m 768
-device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,romfile=
```

需要 root（`/dev/kvm` 是 `crw-rw---- root root`）。本机 `/dev/kvm`
存在，`KVM_GET_API_VERSION = 12`。

---

## 意义

| | TCG | KVM |
|---|---|---|
| guest 启动 | 5–8 分钟 | **7 秒** |
| CPU | 模拟 | 原生（A78/A55） |
| GPU | venus 直通 | venus 直通（相同） |

GPU 链路（virglrenderer → venus → 系统 Mali 驱动）与 TCG/KVM **无关**，
两边完全一样。所以修 GPU 提交路径的 bug，两种模式一起受益。

实测确认：`vkCreateFence` 的失败在 KVM 下与 TCG 下表现完全一致，
说明那是 venus/proxy 的问题，不是虚拟化层的问题。

---

## 待解决

GPU **提交**路径仍然失败（见 `FINDING-venus-blob-crash.md`）：

```
vkCreateFence   -> -1 (VK_ERROR_OUT_OF_HOST_MEMORY)
vkQueueWaitIdle -> -1
vkmark          -> vk::OutOfHostMemoryError
```

设备枚举、VkDevice 创建、全量属性查询都正常，只有带 fence 的提交不行。
