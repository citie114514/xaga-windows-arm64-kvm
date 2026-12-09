#!/usr/bin/env python3
"""
0019 · 在 vkCreateFence 失败时打印真实的 args->ret

背景:
    guest 侧 vkCreateFence 返回 VK_ERROR_OUT_OF_HOST_MEMORY(-1)，
    但宿主侧没有任何日志。venus 里这条路径有两个失败点：

      1. vkr_context_alloc_object() 失败（对象 id 校验 / malloc）
         -> 会把 args->ret 设成 VK_ERROR_OUT_OF_HOST_MEMORY
      2. 厂商驱动 vk->CreateFence() 返回错误
         -> args->ret 就是驱动给的真实错误码

    两者都表现为 -1，分不清。加一行日志即可区分。

用法:
    python3 0019-virgl-log-createfence.patch.py <virglrenderer 源码根>
"""
import os
import sys

SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/xaga-gpu/virglrenderer")
TARGET = os.path.join(SRC, "src/venus/vkr_queue.c")
MARK = "VKR_LOG_CREATEFENCE"

OLD = """static void
vkr_dispatch_vkCreateFence(struct vn_dispatch_context *dispatch,
                           struct vn_command_vkCreateFence *args)
{
   vkr_fence_create_and_add(dispatch->data, args);
}"""

NEW = """static void
vkr_dispatch_vkCreateFence(struct vn_dispatch_context *dispatch,
                           struct vn_command_vkCreateFence *args)
{
   /* ===== VKR_LOG_CREATEFENCE begin ===== */
   struct vkr_fence *f = vkr_fence_create_and_add(dispatch->data, args);
   if (!f) {
      vkr_log("vkCreateFence FAILED ret=%d (obj alloc failed if ret==-1)",
              (int)args->ret);
   } else {
      vkr_log("vkCreateFence ok handle=%p", (void *)f->base.handle.fence);
   }
   /* ===== VKR_LOG_CREATEFENCE end ===== */
}"""


def main():
    with open(TARGET, encoding="utf-8") as f:
        src = f.read()
    if MARK in src:
        print("already applied")
        return 0
    if OLD not in src:
        print("FAIL: anchor not found")
        return 1
    src = src.replace(OLD, NEW, 1)
    with open(TARGET, "w", encoding="utf-8") as f:
        f.write(src)
    print("applied OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
