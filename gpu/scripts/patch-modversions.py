#!/usr/bin/env python3
"""
patch-modversions.py —— 直接改写 .ko 的 __versions 段 CRC

用途：
  在没有匹配的 Module.symvers 时编译内核模块，modpost 会写出错误的 CRC
  （或干脆没有）。这个脚本把 .ko 里 __versions 段的 CRC 替换成正确值。

原理：
  CONFIG_MODVERSIONS=y 的内核，模块的 __versions 段记录了它引用的每个
  导出符号的 CRC：

      struct modversion_info {
          unsigned long crc;              // 8 字节（64 位）
          char name[MODULE_NAME_LEN];     // 56 字节
      };  // 共 64 字节

  内核加载时逐项比对。所以只要把 crc 字段改成内核期望的值即可。

  符号名不用动 —— 它们是模块真实引用的符号，本来就是对的。

用法：
    # 1. 先看当前 CRC
    python patch-modversions.py --dump module.ko

    # 2. 用 CRC 表文件替换（每行 "符号名 0xCRC" 或 "0xCRC 符号名"）
    python patch-modversions.py module.ko crc-table.txt

    # 3. 或者只改一个符号
    python patch-modversions.py module.ko --set module_layout=0x793b17ef

    # 4. 试运行（不写文件）
    python patch-modversions.py module.ko crc-table.txt --dry-run

CRC 表可从内核 Image 提取：
    python extract-crc-from-image.py Image <symbols...>
"""
import os
import re
import struct
import sys

MODULE_NAME_LEN = 56
RECORD_SIZE = 8 + MODULE_NAME_LEN  # 64


def parse_sections(data):
    """返回 {段名: (offset, size, header_offset)}。"""
    if len(data) < 64 or data[:4] != b"\x7fELF":
        return None
    if data[4] != 2 or data[5] != 1:   # 只支持 ELF64 小端
        return None
    try:
        e_shoff = struct.unpack_from("<Q", data, 0x28)[0]
        e_shentsize = struct.unpack_from("<H", data, 0x3A)[0]
        e_shnum = struct.unpack_from("<H", data, 0x3C)[0]
        e_shstrndx = struct.unpack_from("<H", data, 0x3E)[0]
        if not e_shoff or not e_shnum:
            return None
        shstr_hdr = e_shoff + e_shstrndx * e_shentsize
        shstr_off = struct.unpack_from("<Q", data, shstr_hdr + 0x18)[0]
    except struct.error:
        return None

    out = {}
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
        out[name] = (sh_off, sh_size, base)
    return out


def read_versions(data, sections):
    """返回 [(index, symbol, crc, record_offset), ...]。"""
    if "__versions" not in sections:
        return []
    off, size, _ = sections["__versions"]
    items = []
    for i in range(size // RECORD_SIZE):
        b = off + i * RECORD_SIZE
        if b + RECORD_SIZE > len(data):
            break
        crc = struct.unpack_from("<Q", data, b)[0]
        raw = data[b + 8:b + RECORD_SIZE].split(b"\x00")[0]
        name = raw.decode("ascii", "replace")
        if name:
            items.append((i, name, crc, b))
    return items


def load_crc_table(path):
    """从文件读 CRC 表。支持两种格式：
         符号名 0xCRC
         0xCRC 符号名
       忽略 # 开头的注释行。
    """
    table = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            m = re.match(r"^(\S+)\s+(0x[0-9a-fA-F]+)$", line)
            if m:
                table[m.group(1)] = int(m.group(2), 16)
                continue
            m = re.match(r"^(0x[0-9a-fA-F]+)\s+(\S+)$", line)
            if m:
                table[m.group(2)] = int(m.group(1), 16)
                continue
    return table


def main():
    args = sys.argv[1:]
    if not args:
        print(__doc__)
        return 2

    dry_run = "--dry-run" in args
    args = [a for a in args if a != "--dry-run"]

    if "--dump" in args:
        args.remove("--dump")
        if not args:
            print("需要指定 .ko")
            return 2
        path = args[0]
        with open(path, "rb") as f:
            data = f.read()
        secs = parse_sections(data)
        if secs is None:
            print("不是有效的 ELF64 小端文件")
            return 1
        items = read_versions(data, secs)
        print(f"{path}: {len(items)} 条 __versions 记录")
        for _, name, crc, _ in items:
            print(f"  0x{crc:08x}  {name}")
        return 0

    if len(args) < 2:
        print(__doc__)
        return 2

    ko_path = args[0]
    with open(ko_path, "rb") as f:
        data = bytearray(f.read())

    secs = parse_sections(data)
    if secs is None:
        print("不是有效的 ELF64 小端文件")
        return 1

    items = read_versions(data, secs)
    if not items:
        print("没有 __versions 段 —— 该模块不引用任何导出符号，或内核未开 MODVERSIONS")
        return 1

    # 构造 CRC 映射
    table = {}
    if args[1] == "--set":
        for spec in args[2:]:
            if "=" not in spec:
                print(f"格式错误: {spec}（应为 符号名=0xCRC）")
                return 2
            name, val = spec.split("=", 1)
            table[name] = int(val, 16)
    else:
        table = load_crc_table(args[1])

    print(f"模块: {ko_path}")
    print(f"__versions 记录: {len(items)}")
    print(f"CRC 表: {len(table)} 个符号")
    print()

    changed = unchanged = unknown = 0
    for _, name, old_crc, rec_off in items:
        if name not in table:
            print(f"  ????  {name:44s} 0x{old_crc:08x}  (表里没有，保持不变)")
            unknown += 1
            continue
        new_crc = table[name]
        if new_crc == old_crc:
            print(f"  same  {name:44s} 0x{old_crc:08x}")
            unchanged += 1
            continue
        print(f"  PATCH {name:44s} 0x{old_crc:08x} -> 0x{new_crc:08x}")
        struct.pack_into("<Q", data, rec_off, new_crc)
        changed += 1

    print()
    print(f"改动 {changed}  不变 {unchanged}  未知 {unknown}")

    if dry_run:
        print("\n[试运行] 未写入文件")
        return 0

    if changed == 0:
        print("\n没有需要改的，文件未动")
        return 0

    # 备份后写回
    backup = ko_path + ".bak"
    if not os.path.exists(backup):
        with open(backup, "wb") as f:
            with open(ko_path, "rb") as g:
                f.write(g.read())
        print(f"原文件已备份到 {backup}")

    with open(ko_path, "wb") as f:
        f.write(data)
    print(f"已写入 {ko_path}")

    # 复核
    with open(ko_path, "rb") as f:
        data2 = f.read()
    items2 = read_versions(data2, parse_sections(data2))
    bad = [n for _, n, c, _ in items2 if n in table and table[n] != c]
    if bad:
        print(f"警告: 复核失败，{len(bad)} 项未生效: {bad[:5]}")
        return 1
    print("复核通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
