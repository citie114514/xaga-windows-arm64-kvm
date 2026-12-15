#!/usr/bin/env python3
"""最小 VNC 客户端：连 RFB 3.8，发鼠标点击（绝对坐标）。

用法: vncclick.py <host> <port> <x> <y> [button] [double]
"""
import socket
import struct
import sys
import time


def recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        chunk = s.recv(n - len(buf))
        if not chunk:
            raise RuntimeError("connection closed")
        buf += chunk
    return buf


def handshake(host, port):
    s = socket.create_connection((host, port), timeout=15)
    ver = recv_exact(s, 12)
    print("server:", ver.decode(errors="replace").strip())
    s.sendall(b"RFB 003.008\n")
    n = recv_exact(s, 1)[0]
    types = list(recv_exact(s, n))
    print("security types:", types)
    if 1 not in types:
        raise RuntimeError("auth required: %s" % types)
    s.sendall(b"\x01")
    res = struct.unpack(">I", recv_exact(s, 4))[0]
    print("security result:", res)
    if res != 0:
        raise RuntimeError("security failed")
    s.sendall(b"\x01")  # shared
    hdr = recv_exact(s, 24)
    w, h = struct.unpack(">HH", hdr[0:4])
    print("framebuffer: %dx%d" % (w, h))
    # SetPixelFormat: 32bpp, depth 24, big-endian, true colour
    s.sendall(b"\x00\x00\x00\x00" + struct.pack(">BBBBHHHBBBBBB",
              32, 24, 0, 1, 255, 255, 255, 16, 8, 0, 0, 0, 0))
    # SetEncodings: Raw
    s.sendall(struct.pack(">BxH", 2, 1) + struct.pack(">i", 0))
    time.sleep(0.2)
    return s, w, h


def pointer(s, x, y, mask):
    s.sendall(struct.pack(">BBHH", 5, mask, x, y))


def main():
    host, port = sys.argv[1], int(sys.argv[2])
    x, y = int(sys.argv[3]), int(sys.argv[4])
    btn = int(sys.argv[5]) if len(sys.argv) > 5 else 1
    double = (len(sys.argv) > 6 and sys.argv[6] == "double")
    s, w, h = handshake(host, port)
    # 先移动到位（移动能触发 hover）
    pointer(s, x, y, 0)
    time.sleep(0.15)
    pointer(s, x, y, btn)
    time.sleep(0.08)
    pointer(s, x, y, 0)
    if double:
        time.sleep(0.06)
        pointer(s, x, y, btn)
        time.sleep(0.06)
        pointer(s, x, y, 0)
    time.sleep(0.3)
    s.close()
    print("clicked (%d,%d) btn=%d double=%s" % (x, y, btn, double))


if __name__ == "__main__":
    main()
