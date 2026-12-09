#!/usr/bin/env python3
"""
0014 · 修 vkr_device_destroy() 的 mutex 销毁顺序（上游真 bug）

现象:
    venus 渲染一跑就崩，render server 变僵尸：
        FORTIFY: pthread_mutex_lock called on a destroyed mutex
        backtrace: HandleUsingDestroyedMutex -> pthread_mutex_lock
                   -> virgl_render_server (abort)

根因（src/venus/vkr_device.c 的 vkr_device_destroy()）:

    mtx_destroy(&dev->object_mutex);        /* ← 先销毁 */

    if (!list_is_empty(&dev->objects)) {
        list_for_each_entry_safe (struct vkr_object, obj, &dev->objects, track_head)
            vkr_device_object_destroy(ctx, dev, obj);   /* ← 这里要锁它 */
    }

    清理循环里的 vkr_device_object_destroy / vkr_queue_destroy 都会锁
    dev->object_mutex，但它在循环之前就被销毁了。

    glibc 下这是静默 UB（大概率"碰巧"能过），
    Android bionic 的 FORTIFY 会直接 abort。

    这是上游 main b7255563 就有的 bug，由 7d81b255 引入。
    （来源：Haven 的 GPU 加速工程记录 R1 Layer 2，Mali-G715 设备验证）

解法:
    把 mtx_destroy(&dev->object_mutex) 移到清理循环之后。

用法:
    python3 0014-virgl-device-mutex-order.patch.py <virglrenderer 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device.c")
MARK = "VKR_MUTEX_ORDER_FIX"

# 1) 删掉循环之前的那次销毁
OLD_EARLY = """   mtx_destroy(&dev->object_mutex);

   if (!list_is_empty(&dev->objects)) {
      list_for_each_entry_safe (struct vkr_object, obj, &dev->objects, track_head)
         vkr_device_object_destroy(ctx, dev, obj);
   }"""

NEW_EARLY = """   /* ===== VKR_MUTEX_ORDER_FIX begin =====
    * 原来这里就 mtx_destroy(&dev->object_mutex) 了，但下面的清理循环
    * （vkr_device_object_destroy / vkr_queue_destroy）都要锁它。
    * glibc 下是静默 UB，Android bionic FORTIFY 会 abort。
    * 挪到清理循环之后（见下方）。
    */
   if (!list_is_empty(&dev->objects)) {
      list_for_each_entry_safe (struct vkr_object, obj, &dev->objects, track_head)
         vkr_device_object_destroy(ctx, dev, obj);
   }"""

# 2) 在 free_sync_mutex 销毁旁边补上
OLD_LATE = """   mtx_destroy(&dev->free_sync_mutex);"""

NEW_LATE = """   mtx_destroy(&dev->free_sync_mutex);

   /* ===== VKR_MUTEX_ORDER_FIX: 所有用到它的清理都做完了才销毁 ===== */
   mtx_destroy(&dev->object_mutex);"""

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0
    if OLD_EARLY not in src:
        print("ERROR: early anchor not found")
        return 1
    if OLD_LATE not in src:
        print("ERROR: late anchor not found")
        return 1
    src = src.replace(OLD_EARLY, NEW_EARLY, 1)
    src = src.replace(OLD_LATE, NEW_LATE, 1)
    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
