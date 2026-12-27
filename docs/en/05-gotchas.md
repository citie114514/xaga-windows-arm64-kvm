# Troubleshooting after enabling KVM

**English** | [中文](../05-gotchas.md)

## 1. Boot failure or a slow boot after a ROM or OTA update?

| Symptom | What to do |
|---|---|
| First logo stays on screen or the device drops into fastboot | Check the active slot, `tee` base and signature. Early boot may have failed before the kernel started. |
| Second logo for one or two minutes, followed by Android | With NoGZ and stock `vendor_boot`, this can happen on every boot. Allow three minutes before intervening. |
| No change after five minutes | Check ADB availability, TEE initialization and firmware compatibility before rolling back. |

Keep stock backups before updating. Check the active slot against the [firmware table and recovery guide](../../tee/README.en.md). KVM survived an `lk` change in testing. A cross-base patch also booted, but a matching base reduces the risk of TEE OS incompatibility. Verify `/dev/kvm` after boot. Use backups matching the installed firmware for recovery.

The software codec fallback also shortened the second-screen delay in testing. A delay alone does not establish patch failure.

## 2. Hardware video codecs stop working

> **STATUS UPDATE (2026-10-08)**: the earlier conclusion "no workaround, mutually exclusive"
> has been **overturned by re-testing**: with the vendor_boot swcodec fallback patch,
> codecs fully recover via software encoding while KVM keeps working.
> The authoritative, up-to-date write-up lives in the Chinese version:
> [Chinese troubleshooting guide](../05-gotchas.md) and [docs/07-vendor-boot-swcodec.md](../07-vendor-boot-swcodec.md).
> The English text below describes the **bare combination** (NoGZ tee + stock vendor_boot) only.


**Symptoms** (measured on real hardware, three states: before / after / after reverting)

| Function | Before | After | After reverting |
|---|---|---|---|
| Moonlight streaming | ✅ | ❌ **no response** | ✅ restored |
| UU Remote | ✅ | ❌ **unusable** | ✅ restored |
| QQ chat images | ✅ | ❌ **don't display** | ✅ restored |
| Internal storage | ✅ | ⚠️ may not mount at boot | ✅ restored |
| App data | ✅ | ⚠️ may be corrupted | —— |
| **Screen recording / camera video** | ✅ | ❌ **produces 0-byte files** | ✅ restored |

**Reverting to stock restores everything** ✓ — so the fault really is caused by the patch ✓

**Cause**

MediaTek's hardware codecs (mtk-vcodec) go through this dependency chain:

```
mtk_sec_heap      secure memory
gz_tz_system      TEE services provided by GZ
gz_trusty_mod
cmdq_sec_drv      secure command queue
```

The NoGZ patch stops GZ from getting EL2 → the chain breaks ✗ → hardware codec init fails ✗
→ Moonlight / UU Remote / QQ images / thumbnails, screen recording / camera video all affected ✗

**Precise mechanism** (why it is specifically *hardware* codecs that break):

```
MTK's venc / vdec, when open()ed:
   -> use an IPI to the VCP co-processor to query the "supported frame sizes"
   -> and the VCP's READY handshake depends on the EL2 / secure-world chain

After the Android kernel is raised to EL2 (which KVM requires):
   -> the handshake breaks
   -> the size table comes back empty
   -> Codec2's configure() returns EINVAL
   -> the framework / apps DO NOT fall back to software encoding
   -> result: screenrecord produces 0-byte files,
              and Moonlight / UU Remote / QQ images all fail
```

**This explains four things**:

| Observation | Explanation |
|---|---|
| Why it is specifically **hardware** codecs that break | software codecs don't go through VCP, so they're unaffected |
| Why the failure is at the **configure** stage | the size-table query happens right there |
| Why apps **don't degrade gracefully** | they get `EINVAL` and simply give up; they never switch to software |
| Why the `/dev/vdec-fmt` node exists | that node *is* the frame-size table |

> **So: with NoGZ and the stock vendor_boot, hardware codecs were unavailable.**
> **This is the inherent cost of the tee patch and cannot be avoided** — it is not a config or base issue.

The [vendor_boot software codec fallback](../07-vendor-boot-swcodec.md) restored recording, streaming and image previews in testing while keeping KVM enabled. It also reduced boot delay on the tested setup. Software processing increases CPU load and power use, especially at 4K or high frame rates. Results depend on the ROM.

Restore stock `vendor_boot` to remove the fallback. Restore the matching stock `tee` as well to return to the original codec path and give up NoGZ KVM.
