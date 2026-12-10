import io

P = "/home/citie/xaga-gpu/qemu-11.1.2/hw/display/virtio-gpu-virgl.c"

with io.open(P, encoding="utf-8") as f:
    s = f.read()

MARK = "VKR_LOG_ENTRY"

if MARK in s:
    print("already applied")
    raise SystemExit(0)

anchor = """void virtio_gpu_virgl_process_cmd(VirtIOGPU *g,
                                      struct virtio_gpu_ctrl_command *cmd)
{
"""

if anchor not in s:
    print("FAIL: anchor not found")
    raise SystemExit(1)

block = """    /* ===== VKR_LOG_ENTRY begin ===== */
    fprintf(stderr, "QEMUENTER: cmd=%p\\n", (void *)cmd);
    fflush(stderr);
    /* ===== VKR_LOG_ENTRY end ===== */
"""

s = s.replace(anchor, anchor + block, 1)

with io.open(P, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)

print("patched OK")
