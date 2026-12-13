#!/usr/bin/env python3
"""把 BCD 的默认引导项从「Windows Setup(ramdisk)」改造成「Startup partition」引导项。

用法：
    python3 bcd-fix.py <disk_guid> <part_guid> <bcd文件>
    python3 bcd-fix.py            # 用内置默认值 + 默认路径（兼容旧调用）

结构依据（来自实测取证，非猜测）：
  device element = [16B 可选 device GUID][16B packet header][payload]
  packet header  = (ptype, flag<2, payload_end_off, 0)      # 4 × uint32 LE
  ptype: 0=file  5=boot  6=partition  8=vhd
  partition payload = partid(16) + u3(4,恒0) + tabletype(4)[0=GPT/1=MBR] + diskid(16) + u4(16,恒0)
  device GUID 全 0 表示不使用（pybcd: `if any(b[:0x10])` 才解析）
"""
import struct, subprocess, sys, os

DEFAULT_DISK_GUID = 'C914B326-63CF-4954-A4D0-10996FD8B25B'
DEFAULT_PART_GUID = 'B1980FDB-67E3-4D8E-A8F2-B882225BF33F'
BCD_KEY = r'\Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}'


def guid_le(s):
    """GUID 文本 → 磁盘上的 16 字节（前 8 字节小端，后 8 字节原样）"""
    p = s.split('-')
    d1 = struct.pack('<I', int(p[0], 16))
    d2 = struct.pack('<H', int(p[1], 16))
    d3 = struct.pack('<H', int(p[2], 16))
    d4 = bytes.fromhex(p[3] + p[4])
    assert len(d1 + d2 + d3 + d4) == 16
    return d1 + d2 + d3 + d4


def partition_device(part_guid, disk_guid):
    """构造 ptype=6 的 partition device element（88 字节）"""
    partid = guid_le(part_guid)
    diskid = guid_le(disk_guid)
    head = b'\x00' * 16                     # device GUID 全 0 = 不使用
    payload = partid + struct.pack('<I', 0) + struct.pack('<I', 0) + diskid + b'\x00' * 16
    packet = struct.pack('<IIII', 6, 0, 0x10 + len(payload), 0) + payload
    blob = head + packet
    assert len(blob) == 88, len(blob)
    return blob


def hexval(b, t=3):
    return 'hex:%d:%s' % (t, ','.join('%02x' % x for x in b))


def main():
    if len(sys.argv) >= 4:
        disk_guid, part_guid, bcd = sys.argv[1], sys.argv[2], sys.argv[3]
    else:
        disk_guid, part_guid = DEFAULT_DISK_GUID, DEFAULT_PART_GUID
        bcd = sys.argv[1] if len(sys.argv) > 1 else 'bcd'

    dev = partition_device(part_guid, disk_guid)
    print('  partition device element = %d bytes' % len(dev))
    print('    partid=%s' % part_guid)
    print('    diskid=%s' % disk_guid)

    script = []
    for elem in ('11000001', '21000001'):
        script.append('cd %s\\Elements\\%s' % (BCD_KEY, elem))
        script.append('setval 1')
        script.append('Element')
        script.append(hexval(dev))
    script.append('cd %s\\Elements\\12000002' % BCD_KEY)
    script.append('setval 1')
    script.append('Element')
    script.append('string:\\Windows\\system32\\winload.efi')
    script.append('cd %s\\Elements\\12000004' % BCD_KEY)
    script.append('setval 1')
    script.append('Element')
    script.append('string:Windows 11')
    script.append('commit')

    open('/tmp/bcd_fix.hivexsh', 'w').write('\n'.join(script) + '\n')
    # 删除 ramdisk 标志 26000010
    open('/tmp/bcd_del.hivexsh', 'w').write(
        'cd %s\\Elements\\26000010\ndel\ncommit\n' % BCD_KEY)

    for f in ('/tmp/bcd_fix.hivexsh', '/tmp/bcd_del.hivexsh'):
        r = subprocess.run(['hivexsh', '-w', bcd], stdin=open(f),
                           capture_output=True, text=True)
        print('  %s rc=%d %s' % (os.path.basename(f), r.returncode,
                                 r.stderr.strip()[:80]))


if __name__ == '__main__':
    main()