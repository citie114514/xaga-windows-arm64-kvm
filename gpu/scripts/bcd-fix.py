#!/usr/bin/env python3
"""把 BCD 的默认引导项从「Windows Setup(ramdisk)」改造成「Startup partition」引导项。

依据（全部来自实测取证，非猜测）：
  - BCD 结构由 pybcd 的 bcddevice.py 反推：
      device element = [可选 16B device GUID][0x10 字节 packet header][payload]
      packet header = (ptype, flag<2, payload_end_offset, 0)
      ptype: 0=file, 5=boot, 6=partition, 8=vhd
      partition payload = partid(16) + u3(4)=0 + tabletype(4)[0=GPT,1=MBR] + diskid(16) + u4(16)=0
  - device GUID 全 0 表示不使用（pybcd: `if any(b[:0x10])` 才解析）
  - 本盘 GPT：disk=C914B326-63CF-4954-A4D0-10996FD8B25B
             p3(NTFS,Windows)=B1980FDB-67E3-4D8E-A8F2-B882225BF33F
"""
import struct, subprocess, sys, os

DISK_GUID  = 'C914B326-63CF-4954-A4D0-10996FD8B25B'
PART3_GUID = 'B1980FDB-67E3-4D8E-A8F2-B882225BF33F'
BCD_KEY    = r'\Objects\{7619dcc9-fafe-11d9-b411-000476eba25f}'


def guid_le(s):
    """GUID 文本 → 磁盘上的 16 字节（前 8 字节小端，后 8 字节原样）"""
    p = s.split('-')
    d1 = struct.pack('<I', int(p[0], 16))
    d2 = struct.pack('<H', int(p[1], 16))
    d3 = struct.pack('<H', int(p[2], 16))
    d4 = bytes.fromhex(p[3] + p[4])
    assert len(d1 + d2 + d3 + d4) == 16
    return d1 + d2 + d3 + d4


def partition_device():
    """构造 ptype=6 的 partition device element（88 字节）"""
    partid = guid_le(PART3_GUID)
    diskid = guid_le(DISK_GUID)
    head = b'\x00' * 16                     # device GUID 全 0 = 不使用
    payload = partid + struct.pack('<I', 0) + struct.pack('<I', 0) + diskid + b'\x00' * 16
    packet = struct.pack('<IIII', 6, 0, 0x10 + len(payload), 0) + payload
    blob = head + packet
    assert len(blob) == 88, len(blob)
    return blob


def hexval(b, t=3):
    return 'hex:%d:%s' % (t, ','.join('%02x' % x for x in b))


def main():
    bcd = sys.argv[1]
    dev = partition_device()
    print('partition device element =', len(dev), 'bytes')
    print(' ', dev.hex())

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

    body = '\n'.join(script) + '\n'
    open('/tmp/bcd_fix.hivexsh', 'w').write(body)
    print('--- hivexsh 脚本 ---')
    print(body)

    # 删除 ramdisk 标志 26000010
    del_script = 'cd %s\\Elements\\26000010\ndel\ncommit\n' % BCD_KEY
    open('/tmp/bcd_del.hivexsh', 'w').write(del_script)

    for f in ('/tmp/bcd_fix.hivexsh', '/tmp/bcd_del.hivexsh'):
        r = subprocess.run(['hivexsh', '-w', bcd], stdin=open(f), capture_output=True, text=True)
        print('== %s rc=%d' % (os.path.basename(f), r.returncode))
        if r.stdout.strip():
            print(r.stdout.strip()[:600])
        if r.stderr.strip():
            print('ERR:', r.stderr.strip()[:400])


if __name__ == '__main__':
    main()