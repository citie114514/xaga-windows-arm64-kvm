import socket, sys, os
src = r'E:\xaga-vm\woa11.qcow2'
port = int(sys.argv[1]) if len(sys.argv) > 1 else 9000
offset = int(sys.argv[2]) if len(sys.argv) > 2 else 0
size = os.path.getsize(src)
srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(('0.0.0.0', port)); srv.listen(1)
print('listening %d, file %d bytes (%.2f GiB), resume from %d' % (port, size, size/2**30, offset), flush=True)
c, a = srv.accept(); print('connected from', a, flush=True)
sent = 0
sent = offset
with open(src, 'rb') as f:
    f.seek(offset)
    while sent < size:
        b = f.read(1 << 20)
        if not b: break
        try:
            c.sendall(b)
        except Exception as e:
            print('send error at %d: %s' % (sent, e), flush=True); break
        sent += len(b)
        if sent % (256 << 20) < (1 << 20):
            print('sent %.2f GiB (%.1f%%)' % (sent/2**30, sent*100/size), flush=True)
print('done sent=%d / %d' % (sent, size), flush=True)
c.close(); srv.close()
