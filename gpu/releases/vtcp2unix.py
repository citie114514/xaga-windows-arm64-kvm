#!/usr/bin/env python3
"""vtcp2unix.py — 把 unix socket 桥接到 TCP。

vtest（venus 测试传输）只支持 AF_UNIX。guest 里让 venus ICD 连本地 unix
socket，由本脚本转发到宿主机（QEMU user 网络下的 10.0.2.2）。

用法: vtcp2unix.py <unix_socket_path> <host> <port>
"""
import os
import socket
import sys
import threading


def pump(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        for s in (src, dst):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def handle(conn, host, port):
    try:
        up = socket.create_connection((host, port), timeout=10)
    except OSError as exc:
        print(f"connect {host}:{port} failed: {exc}", flush=True)
        conn.close()
        return
    up.settimeout(None)
    conn.settimeout(None)
    t = threading.Thread(target=pump, args=(up, conn), daemon=True)
    t.start()
    pump(conn, up)
    t.join(timeout=1)


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        return 2
    path, host, port = sys.argv[1], sys.argv[2], int(sys.argv[3])

    try:
        os.unlink(path)
    except FileNotFoundError:
        pass

    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(path)
    os.chmod(path, 0o777)
    srv.listen(8)
    print(f"vtcp2unix: {path} -> {host}:{port}", flush=True)

    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn, host, port), daemon=True).start()


if __name__ == "__main__":
    sys.exit(main())
