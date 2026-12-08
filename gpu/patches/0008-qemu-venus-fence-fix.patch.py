#!/usr/bin/env python3
"""
0008 · venus-only 时立即完成 fence（修复 EDK2 固件卡死）

完整因果链（用 QEMU trace + monitor 抓出来的）:

  1. 开 trace 看 virtio-gpu 命令序列:
        virtio_gpu_features virgl 0
        virtio_gpu_cmd_get_display_info
        virtio_gpu_cmd_res_create_2d res 0x1, fmt 0x2, w 640, h 480
        virtio_gpu_cmd_res_back_attach res 0x1
        virtio_gpu_cmd_set_scanout id 0, res 0x1, w 640, h 480
        virtio_gpu_cmd_res_back_detach res 0x1
        virtio_gpu_fence_ctrl fence 0x0, type 0x107     ← 停在这里

  2. monitor 看 guest PC 固定在 0x6fdf74a8（EDK2 DXE 高内存区）:
        0x6fdf74a8:  d53be040  mrs x0, cntvct_el0
        0x6fdf74ac:  d65f03c0  ret
     紧邻 "ASSERT" 字符串 → 是 UEFI 固件在忙等，不是 guest 内核。

  3. screendump 帧缓冲全黑（只有一个灰像素）→ 固件没画出任何东西。

  4. 根因在 virglrenderer:
        int virgl_renderer_create_fence(int client_fence_id, ...)
        {
           if (state.vrend_initialized)
              return vrend_renderer_create_ctx0_fence(fence_id);
           return EINVAL;          ← NO_VIRGL 下永远 EINVAL
        }

  5. QEMU 这边失败只记日志、不通知 guest:
        ret = virgl_renderer_create_fence(...);
        if (ret) {
            qemu_log_mask(LOG_GUEST_ERROR, "...create_fence error...");
        }                          ← fence 永不完成

  固件等 fence → 死循环。

解法:
    venus-only 时 fence 创建失败就直接完成它。
    这些是 2D 刷新命令，本来就没有真正的 GPU 工作要等，
    立即完成是语义正确的。

用法:
    python3 0008-qemu-venus-fence-fix.patch.py <qemu 源码根>
"""
import io, os, sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/qemu-11.1.2")
TARGET = os.path.join(SRC, "hw/display/virtio-gpu-virgl.c")
MARK = "QEMU_VENUS_FENCE_FIX"

FWD_DECL = """
/* ===== QEMU_VENUS_FENCE_FIX: 前置声明 =====
 * virgl_write_fence 定义在 process_cmd 之后，但 venus-only 的
 * fence 立即完成路径需要调用它。
 */
static void virgl_write_fence(void *opaque, uint32_t fence);
/* ===== QEMU_VENUS_FENCE_FIX end ===== */

"""

OLD_FENCE = """    ret = virgl_renderer_create_fence(cmd->cmd_hdr.fence_id, 0);
    if (ret) {
        qemu_log_mask(LOG_GUEST_ERROR,
                      "%s: virgl_renderer_create_fence error: %s",
                      __func__, strerror(ret));
    }
}"""

NEW_FENCE = """    ret = virgl_renderer_create_fence(cmd->cmd_hdr.fence_id, 0);
    if (ret) {
        qemu_log_mask(LOG_GUEST_ERROR,
                      "%s: virgl_renderer_create_fence error: %s",
                      __func__, strerror(ret));
        /* ===== QEMU_VENUS_FENCE_FIX begin =====
         * NO_VIRGL 下 virgl_renderer_create_fence() 永远返回 EINVAL
         * （vrend 没初始化）。固件/内核等不到 fence 就死循环。
         * 这些命令没有真正的 GPU 工作要等，直接完成 fence。
         */
        {
            const char *nv = getenv("QEMU_VENUS_NO_VREND");
            if (nv && *nv && strcmp(nv, "0") != 0) {
                virgl_write_fence(g, cmd->cmd_hdr.fence_id);
            }
        }
        /* ===== QEMU_VENUS_FENCE_FIX end ===== */
    }
}"""

ANCHOR_FUNC = "void virtio_gpu_virgl_process_cmd(VirtIOGPU *g,"

def main():
    src = io.open(TARGET, encoding='utf-8', errors='replace').read()
    if MARK in src:
        print("already patched")
        return 0
    if OLD_FENCE not in src:
        print("ERROR: fence anchor not found")
        return 1
    if ANCHOR_FUNC not in src:
        print("ERROR: process_cmd anchor not found")
        return 1
    src = src.replace(ANCHOR_FUNC, FWD_DECL + ANCHOR_FUNC, 1)
    src = src.replace(OLD_FENCE, NEW_FENCE, 1)
    io.open(TARGET, 'w', encoding='utf-8').write(src)
    print("patched:", TARGET)
    return 0

if __name__ == "__main__":
    sys.exit(main())
