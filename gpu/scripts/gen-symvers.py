#!/usr/bin/env python3
"""
gen-symvers.py —— 从内核 Image 生成 Module.symvers

背景：
  交叉编译内核模块时，modpost 需要 Module.symvers 才能生成
  __versions 段（符号 CRC 表）。没有它，__versions 段大小为 0，
  内核加载模块时会因 CRC 不匹配而拒绝。

  但目标设备上没有 Module.symvers（内核是别人编的）。
  解法：从内核 Image 里直接提取 CRC，生成一个 Module.symvers。

Module.symvers 格式（5.10，tab 分隔）：
    <CRC>\t<symbol>\t<module>\t<export type>

  export type: EXPORT_SYMBOL / EXPORT_SYMBOL_GPL / EXPORT_SYMBOL_GPL_FUTURE

用法：
    python gen-symvers.py <Image> <输出路径> [符号列表...]
    python gen-symvers.py <Image> <输出路径> --all
"""
import struct
import sys

# 从 xaga 设备实测（2026-12-11）
KERNEL_BASE = 0xFFFFFFC008000000

# name: (ksymtab_start, ksymtab_stop, kcrctab_start, kcrctab_stop, export_type)
SECTIONS = {
    "core": (0xFFFFFFC00A060590, 0xFFFFFFC00A0724F4,
             0xFFFFFFC00A08B8E0, 0xFFFFFFC00A0918AC,
             "EXPORT_SYMBOL"),
    "gpl":  (0xFFFFFFC00A0724F4, 0xFFFFFFC00A08B8E0,
             0xFFFFFFC00A0918AC, 0xFFFFFFC00A099F50,
             "EXPORT_SYMBOL_GPL"),
}

KSYM_SIZE = 12
CRC_SIZE = 4


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    image, outpath = sys.argv[1], sys.argv[2]
    rest = sys.argv[3:]

    with open(image, "rb") as f:
        data = f.read()

    def v2o(va):
        off = va - KERNEL_BASE
        return off if 0 <= off < len(data) else None

    def cstr(va, limit=128):
        off = v2o(va)
        if off is None:
            return None
        end = data.find(b"\x00", off, off + limit)
        return data[off:end].decode("ascii", "replace") if end >= 0 else None

    # 先建全表
    table = {}   # symbol -> (crc, export_type)
    for sec, (ks_start, ks_stop, kc_start, kc_stop, etype) in SECTIONS.items():
        n = min((ks_stop - ks_start) // KSYM_SIZE,
                (kc_stop - kc_start) // CRC_SIZE)
        for i in range(n):
            ent = ks_start + i * KSYM_SIZE
            eo = v2o(ent)
            if eo is None:
                break
            raw = data[eo:eo + KSYM_SIZE]
            if len(raw) < KSYM_SIZE:
                break
            _, name_off, _ = struct.unpack("<iii", raw)
            name = cstr(ent + 4 + name_off)
            if not name:
                continue
            co = v2o(kc_start + i * CRC_SIZE)
            if co is None:
                continue
            crc = struct.unpack("<I", data[co:co + CRC_SIZE])[0]
            table[name] = (crc, etype)

    print(f"Image: {image}")
    print(f"提取到 {len(table)} 个导出符号")

    # 决定输出哪些
    if rest and rest[0] == "--all":
        chosen = sorted(table)
    elif rest:
        chosen = rest
    else:
        # 默认输出 udmabuf 需要的
        chosen = [
            "module_layout",
            "dma_buf_export", "dma_buf_fd", "dma_buf_detach",
            "dma_buf_map_attachment", "dma_buf_unmap_attachment",
            "dma_buf_vmap", "dma_buf_vunmap",
            "misc_register", "misc_deregister",
            "sg_alloc_table_from_pages", "sg_free_table",
            "shmem_read_mapping_page_gfp",
            "dma_map_sg_attrs", "dma_unmap_sg_attrs",
            "dma_sync_sg_for_cpu", "dma_sync_sg_for_device",
            "fget", "fput", "kfree", "memdup_user", "vm_insert_page",
        ]

    lines = []
    missing = []
    for s in chosen:
        if s in table:
            crc, etype = table[s]
            # module 字段：vmlinux 表示来自内核本体
            lines.append(f"0x{crc:08x}\t{s}\tvmlinux\t{etype}")
        else:
            missing.append(s)

    with open(outpath, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")

    print(f"写入 {outpath}: {len(lines)} 条")
    if missing:
        print(f"未找到 {len(missing)} 个: {', '.join(missing[:8])}")
        if len(missing) > 8:
            print(f"  ... 共 {len(missing)} 个")
    return 0


if __name__ == "__main__":
    sys.exit(main())
