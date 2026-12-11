#!/usr/bin/env python3
"""
extract-crc-from-image.py —— 从内核 Image 提取导出符号的 CRC

背景：
  CONFIG_MODVERSIONS=y 的内核，模块加载时会校验每个引用符号的 CRC。
  CRC 存在 __kcrctab / __kcrctab_gpl 段里，与 __ksymtab / __ksymtab_gpl
  一一对应、顺序一致。

  但 kallsyms 里没有 __crc_<symbol> 这种符号名（5.10 已改名），
  所以不能直接查。正确做法是从 Image 里按索引算。

原理：
  1. 从 /proc/kallsyms 拿到段边界（需要在设备上跑，或手工填入）
  2. __ksymtab 每项 12 字节（ARM64 + CONFIG_HAVE_ARCH_PREL32_RELOCATIONS）：
       int value_offset;      // 符号地址 = &value_offset + value_offset
       int name_offset;       // 名字地址 = &name_offset  + name_offset
       int namespace_offset;
  3. __kcrctab 每项 4 字节（CRC32）
  4. 第 i 个 ksymtab 项对应第 i 个 kcrctab 项

用法：
    python extract-crc-from-image.py <Image> <symbol> [symbol...]

    # 或从文件读符号列表
    python extract-crc-from-image.py <Image> --file symbols.txt
"""
import struct
import sys

# ---- 默认段边界（2026-12-11 从 xaga 设备 /proc/kallsyms 实测）----
# 换设备/换内核必须重新采集
KERNEL_BASE = 0xFFFFFFC008000000

SECTIONS = {
    # name: (ksymtab_start, ksymtab_stop, kcrctab_start, kcrctab_stop)
    "core": (0xFFFFFFC00A060590, 0xFFFFFFC00A0724F4,
             0xFFFFFFC00A08B8E0, 0xFFFFFFC00A0918AC),
    "gpl":  (0xFFFFFFC00A0724F4, 0xFFFFFFC00A08B8E0,
             0xFFFFFFC00A0918AC, 0xFFFFFFC00A099F50),
}

KSYM_SIZE = 12   # struct kernel_symbol (PREL32)
CRC_SIZE = 4


class ImageReader:
    def __init__(self, path):
        with open(path, "rb") as f:
            self.data = f.read()
        self.base = KERNEL_BASE

    def v2o(self, va):
        """虚拟地址 -> 文件偏移。越界返回 None。"""
        off = va - self.base
        if 0 <= off < len(self.data):
            return off
        return None

    def read(self, va, n):
        off = self.v2o(va)
        if off is None or off + n > len(self.data):
            return None
        return self.data[off:off + n]

    def cstr(self, va, limit=128):
        off = self.v2o(va)
        if off is None:
            return None
        end = self.data.find(b"\x00", off, off + limit)
        if end < 0:
            return None
        return self.data[off:end].decode("ascii", "replace")

    def build_table(self):
        """返回 {symbol_name: crc}。"""
        table = {}
        for sec, (ks_start, ks_stop, kc_start, kc_stop) in SECTIONS.items():
            n_sym = (ks_stop - ks_start) // KSYM_SIZE
            n_crc = (kc_stop - kc_start) // CRC_SIZE
            if n_sym != n_crc:
                print(f"警告: {sec} 段符号数不一致 {n_sym} vs {n_crc}，取较小值",
                      file=sys.stderr)
            count = min(n_sym, n_crc)

            for i in range(count):
                ent_va = ks_start + i * KSYM_SIZE
                raw = self.read(ent_va, KSYM_SIZE)
                if raw is None:
                    break
                value_off, name_off, _ = struct.unpack("<iii", raw)

                name_va = (ent_va + 4 + name_off) & 0xFFFFFFFFFFFFFFFF
                name = self.cstr(name_va)
                if not name:
                    continue

                crc_raw = self.read(kc_start + i * CRC_SIZE, CRC_SIZE)
                if crc_raw is None:
                    continue
                crc = struct.unpack("<I", crc_raw)[0]
                table[name] = crc
        return table


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    image = sys.argv[1]

    want = []
    if sys.argv[2] == "--file":
        with open(sys.argv[3], encoding="utf-8") as f:
            want = [ln.strip() for ln in f if ln.strip() and not ln.startswith("#")]
    else:
        want = sys.argv[2:]

    reader = ImageReader(image)
    print(f"Image: {image}  ({len(reader.data):,} 字节)")
    print(f"基址 : 0x{KERNEL_BASE:016x}")
    print("构建符号表...", end=" ", flush=True)
    table = reader.build_table()
    print(f"{len(table)} 个导出符号")
    print()

    found, missing = {}, []
    for s in want:
        if s in table:
            found[s] = table[s]
        else:
            missing.append(s)

    print("=" * 70)
    print("CRC 结果")
    print("=" * 70)
    for s in want:
        if s in found:
            print(f"  0x{found[s]:08x}  {s}")
        else:
            print(f"  {'MISS':>10s}  {s}")

    if missing:
        print(f"\n未找到 {len(missing)} 个（可能未导出，或名字不同）")

    # 输出可直接用于 MODULE_INFO 的格式
    if found:
        print()
        print("=" * 70)
        print("可直接粘贴进模块源码：")
        print("=" * 70)
        print("MODULE_INFO(vermagic, VERMAGIC_STRING);")
        for s, c in found.items():
            print(f'MODULE_INFO(crc_{s}, "0x{c:08x}");')

    return 0 if not missing else 1


if __name__ == "__main__":
    sys.exit(main())
