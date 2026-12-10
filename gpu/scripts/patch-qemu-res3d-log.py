import io

P = "/home/citie/xaga-gpu/qemu-11.1.2/hw/display/virtio-gpu-virgl.c"

with io.open(P, encoding="utf-8") as f:
    s = f.read()

MARK = "VKR_LOG_RES_CREATE_3D"

if MARK in s:
    print("already applied")
    raise SystemExit(0)

anchor = """    trace_virtio_gpu_cmd_res_create_3d(c3d.resource_id, c3d.format,
                                       c3d.width, c3d.height, c3d.depth);
"""

if anchor not in s:
    print("FAIL: anchor not found")
    raise SystemExit(1)

block = """    /* ===== VKR_LOG_RES_CREATE_3D begin ===== */
    fprintf(stderr, "QEMU: RESOURCE_CREATE_3D id=%u w=%u h=%u fmt=%u target=%u ctx=%u\\n",
            c3d.resource_id, c3d.width, c3d.height, c3d.format, c3d.target,
            c3d.hdr.ctx_id);
    fflush(stderr);
    /* ===== VKR_LOG_RES_CREATE_3D end ===== */
"""

s = s.replace(anchor, anchor + block, 1)

with io.open(P, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)

print("patched OK")
