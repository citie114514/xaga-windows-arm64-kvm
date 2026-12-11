#!/usr/bin/env python3
"""
extract-modversions.py —— 从一批 .ko 提取完整的符号 CRC 表

原理：
  CONFIG_MODVERSIONS=y 的内核，每个模块的 __versions 段记录了
  它引用的所有导出符号的 CRC：

    struct modversion_info {
        unsigned long crc;      // 8 字节（64 位）
        char name[MODULE_NAME_LEN];  // 56 字节
    };  // 共 64 字节

  把所有模块的 __versions 汇总，就能得到符号 CRC 的全景表。
  同一个符号在不同模块里的 CRC 必然一致（否则内核拒绝加载），
  所以可以交叉验证。

用法：
    python extract-modversions.py <包含 .ko 的目录> [输出文件]
"""
import os
import struct
import sys
from collections import defaultdict

MODULE_NAME_LEN = 56
RECORD_SIZE = 8 + MODULE_NAME_LEN  # 64


def parse_elf_sections(data):
    """返回 [(name, offset, size), ...]，失败返回 None。"""
    if len(data) < 64 or data[:4] != b"\x7fELF":
        return None
    # 只处理 64 位小端
    if data[4] != 2 or data[5] != 1:
        return None
    try:
        e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
        e_shentsize = struct.unpack_from("<H", data, 0x3A)[0]
        e_shnum = struct.unpack_from("<H", data, 0x3C)[0]
        e_shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
        if e_shoff == 0 or e_shnum == 0:
            return None
        shstr_hdr = e_shoff + e_shstrndx * e_shentsize
        shstr_off = struct.unpack_from("<Q", data, shstr_hdr + 0x18)[0]
    except struct.error:
        return None

    sections = []
    for i in range(e_shnum):
        base = e_shoff + i * e_shentsize
        try:
            name_off = struct.unpack_from("<I", data, base)[0]
            sh_off = struct.unpack_from("<Q", data, base + 0x18)[0]
            sh_size = struct.unpack_from("<Q", data, base + 0x20)[0]
        except struct.error:
            continue
        end = data.find(b"\x00", shstr_off + name_off)
        name = data[shstr_off + name_off:end].decode("ascii", "replace")
        sections.append((name, sh_off, sh_size))
    return sections


def extract_from_file(path):
    """返回 {symbol: crc} 与 vermagic。"""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return {}, None

    sections = parse_elf_sections(data)
    if not sections:
        return {}, None

    secmap = {n: (o, s) for n, o, s in sections}

    # --- __versions ---
    symbols = {}
    if "__versions" in secmap:
        off, size = secmap["__versions"]
        count = size // RECORD_SIZE
        for i in range(count):
            b = off + i * RECORD_SIZE
            if b + RECORD_SIZE > len(data):
                break
            crc = struct.unpack_from("<Q", data, b)[0]
            raw = data[b + 8:b + RECORD_SIZE].split(b"\x00")[0]
            name = raw.decode("ascii", "replace")
            if name:
                symbols[name] = crc

    # --- vermagic ---
    vermagic = None
    if ".modinfo" in secmap:
        off, size = secmap[".modinfo"]
        blob = data[off:off + size]
        idx = blob.find(b"vermagic=")
        if idx >= 0:
            end = blob.find(b"\x00", idx)
            vermagic = blob[idx:end].decode("ascii", "replace")

    return symbols, vermagic


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    root = sys.argv[1]
    outpath = sys.argv[2] if len(sys.argv) > 2 else "modversions-table.txt"

    kos = []
    for dirpath, _, files in os.walk(root):
        for fn in files:
            if fn.endswith(".ko"):
                kos.append(os.path.join(dirpath, fn))
    kos.sort()

    # 汇总：symbol -> {crc: [出现它的模块]}
    table = defaultdict(lambda: defaultdict(list))
    vermagics = defaultdict(int)
    parsed = 0

    for path in kos:
        syms, vm = extract_from_file(path)
        if not syms and not vm:
            continue
        parsed += 1
        if vm:
            vermagics[vm] += 1
        short = os.path.basename(path)
        for name, crc in syms.items():
            table[name][crc].append(short)

    # ---------- 报告 ----------
    lines = []
    def emit(s=""):
        lines.append(s)

    emit("=" * 78)
    emit("符号 CRC 表（从 .ko 的 __versions 段提取）")
    emit("=" * 78)
    emit(f"扫描 .ko 文件: {len(kos)}  成功解析: {parsed}")
    emit(f"不同符号: {len(table)}")
    emit("")

    emit("--- vermagic 分布 ---")
    for vm, n in sorted(vermagics.items(), key=lambda x: -x[1]):
        emit(f"  {n:4d} 个模块  {vm}")
    emit("")

    # 冲突检测：同一符号出现多个 CRC 说明混入了别的内核版本
    conflicts = {s: c for s, c in table.items() if len(c) > 1}
    emit(f"--- CRC 冲突的符号: {len(conflicts)} ---")
    for s in sorted(conflicts)[:20]:
        emit(f"  {s}")
        for crc, mods in conflicts[s].items():
            emit(f"      0x{crc:08x}  <- {', '.join(mods[:3])}")
    if conflicts:
        emit("  （冲突说明这些 .ko 来自不同内核版本，取多数派的 CRC）")
    emit("")

    # udmabuf 关心的符号
    want = [
        "module_layout",
        "dma_buf_export", "dma_buf_fd", "dma_buf_detach",
        "dma_buf_map_attachment", "dma_buf_unmap_attachment",
        "dma_buf_vmap", "dma_buf_vunmap",
        "misc_register", "misc_deregister",
        "sg_alloc_table_from_pages", "sg_free_table",
        "shmem_read_mapping_page_gfp",
        "dma_buf_get", "dma_buf_put",
        "vm_insert_page", "vmf_insert_page",
        "filemap_fault",
    ]
    emit("--- udmabuf 需要的符号 ---")
    missing = []
    for s in want:
        if s in table:
            # 取出现次数最多的 CRC
            best = max(table[s].items(), key=lambda kv: len(kv[1]))
            crc, mods = best
            emit(f"  OK    {s:32s} 0x{crc:08x}   ({len(mods)} 个模块引用)")
        else:
            emit(f"  MISS  {s:32s}")
            missing.append(s)
    emit("")

    if missing:
        emit(f"缺失 {len(missing)} 个符号，需要别的来源（vmlinux 或试错法）")
        emit("")

    # 完整表
    emit("--- 完整符号表（按字母序）---")
    for s in sorted(table):
        best = max(table[s].items(), key=lambda kv: len(kv[1]))
        crc = best[0]
        emit(f"  {s:44s} 0x{crc:08x}")

    text = "\n".join(lines) + "\n"
    with open(outpath, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)

    # 终端只打印摘要
    print("\n".join(lines[:lines.index("--- 完整符号表（按字母序）---")]))
    print(f"\n完整表已写入: {outpath}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
