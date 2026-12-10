#!/usr/bin/env python3
"""最小 VNC 客户端：连 RFB 3.8，取一帧 Raw 编码的画面，存成 PNG。

用法: vncsnap.py <host> <port> <out.png>
"""
import socket
import struct
import sys
import zlib


def recv_exact(s, n):
    buf = b""
    while len(buf) < n:
        chunk = s.recv(n - len(buf))
        if not chunk:
            raise RuntimeError("connection closed (wanted %d, got %d)" % (n, len(buf)))
        buf += chunk
    return buf


def write_png(path, w, h, rgb_rows):
    """rgb_rows: list of bytes, each h*3 long (top-to-bottom)"""
    raw = b"".join(b"\x00" + row for row in rgb_rows)

    def chunk(tag, data):
        c = struct.pack(">I", len(data)) + tag + data
        c += struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        return c

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 6))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main():
    host, port, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    s = socket.create_connection((host, port), timeout=15)

    ver = recv_exact(s, 12)
    print("server version:", ver.decode(errors="replace").strip())
    s.sendall(b"RFB 003.008\n")

    n = recv_exact(s, 1)[0]
    types = list(recv_exact(s, n))
    print("security types:", types)
    if 1 not in types:
        raise RuntimeError("server requires auth, types=%s" % types)
    s.sendall(b"\x01")

    res = struct.unpack(">I", recv_exact(s, 4))[0]
    print("security result:", res)
    if res != 0:
        raise RuntimeError("security failed")

    s.sendall(b"\x01")  # ClientInit, shared

    w, h = struct.unpack(">HH", recv_exact(s, 4))
    pf = recv_exact(s, 16)
    name_len = struct.unpack(">I", recv_exact(s, 4))[0]
    name = recv_exact(s, name_len).decode(errors="replace")
    print("framebuffer: %dx%d  name=%r" % (w, h, name))

    # SetPixelFormat: 32bpp, depth 24, true colour, big-endian, RGB shifts
    s.sendall(b"\x00\x00\x00\x00" + struct.pack(
        ">BBBBHHHBBBxxx",
        32, 24, 0, 1,          # bits-per-pixel, depth, big-endian, true-colour
        255, 255, 255,         # max R,G,B
        16, 8, 0,              # shifts: R<<16, G<<8, B
    ))

    # SetEncodings: Raw only
    s.sendall(struct.pack(">BxH", 2, 1) + struct.pack(">i", 0))

    # FramebufferUpdateRequest: non-incremental, full screen
    s.sendall(struct.pack(">BBHHHH", 3, 0, 0, 0, w, h))

    msg = recv_exact(s, 1)[0]
    if msg != 0:
        raise RuntimeError("unexpected message type %d" % msg)
    recv_exact(s, 1)
    nrects = struct.unpack(">H", recv_exact(s, 2))[0]
    print("rects:", nrects)

    canvas = [[(0, 0, 0)] * w for _ in range(h)]

    for _ in range(nrects):
        x, y, rw, rh, enc = struct.unpack(">HHHHi", recv_exact(s, 12))
        if enc != 0:
            raise RuntimeError("unexpected encoding %d" % enc)
        data = recv_exact(s, rw * rh * 4)
        for row in range(rh):
            base = row * rw * 4
            for col in range(rw):
                p = base + col * 4
                # 我们请求的是 big-endian 32bpp，按字节顺序取 RGB
                # 大端 32bpp, shifts R=16 G=8 B=0: 字节序是 [R][G][B][unused]
                canvas[y + row][x + col] = (data[p], data[p + 1], data[p + 2])

    rows = []
    for row in canvas:
        rows.append(bytes(v for px in row for v in px))

    write_png(out, w, h, rows)
    print("saved:", out)


if __name__ == "__main__":
    main()
