#!/usr/bin/env python3
"""
0027 · 给 Android 的 AHB 补上 vkr_gbm_bo_get_fd 的真实现

这是整条链最后缺的一块。

链路回顾（见 FINDING-venus-proxy-fd.md）：
    Mali 不能导出 dma_buf → 只能走 OPAQUE
    OPAQUE 在 Android 上要靠 AHB 外部分配（补丁 0001）
    但 `vkr_device_memory_export_blob()` 走到 `mem->gbm_bo` 分支时调用
    `vkr_gbm_bo_get_fd(mem->gbm_bo)`，而关掉 ENABLE_GBM_ALLOCATION 时
    这个函数是个桩：

        static inline int
        vkr_gbm_bo_get_fd(ASSERTED void *gbm_bo)
        {
           vkr_log("minigbm_allocation is not enabled");
           assert(!gbm_bo);
           return -1;
        }

    于是 OPAQUE 导出永远拿不到 fd → blob 建不起来 → guest mmap 失败。

    但 `mem->gbm_bo` 在 Android 上存的其实就是 `AHardwareBuffer*`
    （见 0001 的 vkr_ahb_alloc），它的 native_handle 里就有 fd。

做法：
    新增 `vkr_ahb_get_fd(void *ahb)`，从 AHardwareBuffer 的
    native_handle 里 dup 出 fd；把 `vkr_gbm_bo_get_fd` 在 Android 上
    转调它。非 Android 保持原来的桩。
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_AHB_GET_FD"

# 1) 在桩前面加前向声明
DECL_OLD = """static inline int
vkr_gbm_bo_get_fd(ASSERTED void *gbm_bo)
{
   vkr_log("minigbm_allocation is not enabled");
   assert(!gbm_bo);
   return -1;
}"""

DECL_NEW = """/* ===== VKR_AHB_GET_FD begin ===== */
#if defined(__ANDROID__)
static int vkr_ahb_get_fd(void *ahb);
#endif
/* ===== VKR_AHB_GET_FD end ===== */

static inline int
vkr_gbm_bo_get_fd(ASSERTED void *gbm_bo)
{
#if defined(__ANDROID__)
   /* mem->gbm_bo 在 Android 上其实是 AHardwareBuffer*（见 vkr_ahb_alloc） */
   return vkr_ahb_get_fd(gbm_bo);
#else
   vkr_log("minigbm_allocation is not enabled");
   assert(!gbm_bo);
   return -1;
#endif
}"""

# 2) 在 AHB 区块里定义真实现（放在 vkr_ahb_alloc 之后、vkr_ahb_free 之前）
IMPL_OLD = """static inline void
vkr_ahb_free(void *ahb)
{
   if (ahb)
      AHardwareBuffer_release((AHardwareBuffer *)ahb);
}"""

IMPL_NEW = """/* ===== VKR_AHB_GET_FD begin =====
 * OPAQUE 导出需要从 AHB 拿一个可传出去的 fd。
 */
static int
vkr_ahb_get_fd(void *ahb)
{
   if (!ahb)
      return -1;

   const native_handle_t *nh =
      AHardwareBuffer_getNativeHandle((const AHardwareBuffer *)ahb);
   if (!nh || nh->numFds < 1) {
      vkr_log("AHB has no fd for export");
      return -1;
   }

   const int fd = os_dupfd_cloexec(nh->data[0]);
   if (fd < 0) {
      vkr_log("AHB fd dup for export failed: %s", strerror(errno));
      return -1;
   }
   return fd;
}
/* ===== VKR_AHB_GET_FD end ===== */

static inline void
vkr_ahb_free(void *ahb)
{
   if (ahb)
      AHardwareBuffer_release((AHardwareBuffer *)ahb);
}"""


def patch(old, new, label):
    with open(TARGET, encoding="utf-8") as f:
        s = f.read()
    if new in s:
        print("%s: already applied" % label)
        return True
    if old not in s:
        print("%s: FAIL anchor not found" % label)
        return False
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(s.replace(old, new, 1))
    print("%s: applied" % label)
    return True


ok = patch(DECL_OLD, DECL_NEW, "stub")
ok = patch(IMPL_OLD, IMPL_NEW, "impl") and ok
sys.exit(0 if ok else 1)
