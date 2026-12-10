import io

P = "/home/citie/xaga-gpu/qemu-11.1.2/hw/display/virtio-gpu-virgl.c"

with io.open(P, encoding="utf-8") as f:
    s = f.read()

MARK = "VKR_LOG_ALL_CMDS"

if MARK in s:
    print("already applied")
    raise SystemExit(0)

anchor = """    bool cmd_suspended = false;
    int ret;

    VIRTIO_GPU_FILL_CMD(cmd->cmd_hdr);
"""

if anchor not in s:
    print("FAIL: anchor not found")
    raise SystemExit(1)

block = """    /* ===== VKR_LOG_ALL_CMDS begin ===== */
    fprintf(stderr, "QEMUCMD: type=0x%x ctx=%u\\n", cmd->cmd_hdr.type, cmd->cmd_hdr.ctx_id);
    fflush(stderr);
    /* ===== VKR_LOG_ALL_CMDS end ===== */
"""

s = s.replace(anchor, anchor + block, 1)

with io.open(P, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)

print("patched OK")
