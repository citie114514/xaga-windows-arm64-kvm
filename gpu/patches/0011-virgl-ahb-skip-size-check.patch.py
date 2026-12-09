#!/usr/bin/env python3
"""
0011 · AHB 分配的 fd 跳过 dma_buf 尺寸检查

现象（vkmark 崩溃）:
    virgl_render_server: vkr: mem dma_buf_size 0 < blob_size 4096
    FORTIFY: pthread_mutex_lock called on a destroyed mutex
    render server 变僵尸

根因链:
    1. src/venus/vkr_device_memory.c 的 Android 分支确实调了 AHB 分配器
       （0001 补丁的 vkr_ahb_alloc）：

           #if defined(__ANDROID__) && !defined(ENABLE_GBM_ALLOCATION)
           args->ret = vkr_ahb_alloc(physical_dev, alloc_info, &gbm_bo, &local_import_info);
           ...
           #endif
           ...
           valid_fd_types = 1 << VIRGL_RESOURCE_FD_DMABUF;   ← 仍标记成 DMABUF

    2. 导出时按 DMABUF 处理，做尺寸检查：

           if (fd_type == VIRGL_RESOURCE_FD_DMABUF) {
               const off_t dma_buf_size = lseek(fd, 0, SEEK_END);
               if (dma_buf_size < 0 || (uint64_t)dma_buf_size < blob_size) {
                   vkr_log("mem dma_buf_size %lld < blob_size %" PRIu64, ...);
                   close(fd); return false;
               }
           }

    3. **AHB 的 fd 不支持 lseek**，返回 0 → 判定失败 → 上层拿不到 blob →
       后续释放路径撞已销毁的 mutex → abort。

解法:
    AHB 场景下跳过尺寸检查（尺寸 0 是预期的，不是错误）。
    用环境变量 VKR_ALLOW_ZERO_SIZE_FD=1 控制，不影响其它平台。

用法:
    python3 0011-virgl-ahb-skip-size-check.patch.py <virglrenderer 源码根>
    运行: VKR_ALLOW_ZERO_SIZE_FD=1 ./virgl_render_server ...
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_device_memory.c")
MARK = "VKR_ALLOW_ZERO_SIZE_FD"

OLD = """   if (fd_type == VIRGL_RESOURCE_FD_DMABUF) {
      const off_t dma_buf_size = lseek(fd, 0, SEEK_END);
      if (dma_buf_size < 0 || (uint64_t)dma_buf_size < blob_size) {
         vkr_log("mem dma_buf_size %lld < blob_size %" PRIu64, (long long)dma_buf_size,
                 blob_size);
         close(fd);
         return false;
      }
   }"""

NEW = """   if (fd_type == VIRGL_RESOURCE_FD_DMABUF) {
      const off_t dma_buf_size = lseek(fd, 0, SEEK_END);
      /* ===== VKR_ALLOW_ZERO_SIZE_FD begin =====
       * Android 上内存来自 AHB（见 vkr_ahb_alloc），AHB 的 fd 不支持 lseek，
       * 返回 0 是预期行为而不是错误。这里跳过尺寸检查。
       */
      const bool allow_zero = getenv("VKR_ALLOW_ZERO_SIZE_FD") != NULL;
      if (!allow_zero && (dma_buf_size < 0 || (uint64_t)dma_buf_size < blob_size)) {
         vkr_log("mem dma_buf_size %lld < blob_size %" PRIu64, (long long)dma_buf_size,
                 blob_size);
         close(fd);
         return false;
      }
      /* ===== VKR_ALLOW_ZERO_SIZE_FD end ===== */
   }"""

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
