import io
import re

P = "/home/citie/xaga-gpu/qemu-11.1.2/hw/display/virtio-gpu-virgl.c"

with io.open(P, encoding="utf-8") as f:
    s = f.read()

# 先把可能已经写坏的那段整体去掉
start = s.find("    /* ===== VKR_LOG_BLOB_CREATE begin ===== */")
end = s.find("    /* ===== VKR_LOG_BLOB_CREATE end ===== */")
if start >= 0 and end > start:
    end += len("    /* ===== VKR_LOG_BLOB_CREATE end ===== */\n")
    s = s[:start] + s[end:]
    print("removed broken block")

anchor = "    trace_virtio_gpu_cmd_res_create_blob(cblob.resource_id, cblob.size);"
if anchor not in s:
    print("FAIL: anchor not found")
    raise SystemExit(1)

block = (
    "    /* ===== VKR_LOG_BLOB_CREATE begin ===== */\n"
    "    fprintf(stderr, \"QEMU: RESOURCE_CREATE_BLOB id=%u size=%llu blob_mem=%u blob_id=%llu flags=0x%x ctx=%u\\n\",\n"
    "            cblob.resource_id, (unsigned long long)cblob.size, cblob.blob_mem,\n"
    "            (unsigned long long)cblob.blob_id, cblob.blob_flags, cblob.hdr.ctx_id);\n"
    "    fflush(stderr);\n"
    "    /* ===== VKR_LOG_BLOB_CREATE end ===== */\n"
)

s = s.replace(anchor, block + anchor, 1)

with io.open(P, "w", encoding="utf-8", newline="\n") as f:
    f.write(s)

print("qemu patched OK")
