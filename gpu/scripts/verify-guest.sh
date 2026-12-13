#!/bin/bash
# verify-guest.sh —— 启动 Win11 guest，等待，截图，OCR，输出屏幕文字
# 用法：bash verify-guest.sh [等待秒数] [镜像路径]
set -u
WAIT="${1:-180}"
DISK="${2:-/data/local/tmp/vm/win11e.qcow2}"
S="192.168.31.236:34447"
WS=/mnt/c/Users/Administrator/Documents/deepseek-harness/default-workspace

echo "===== 1) 启动 QEMU（smp=1 + ramfb，已验证能出 GUI）====="
adb -s "$S" shell "su -c '
for p in \$(pidof qemu-system-aarch64); do kill -9 \$p; done; sleep 2
cp /data/local/tmp/qemu-a64/share/edk2-arm-vars.fd /data/local/tmp/vm/vars-v.fd
cd /data/local/tmp/qemu-a64
export LD_LIBRARY_PATH=/data/local/tmp/venus2:/data/local/tmp/qemu-a64
setsid ./qemu-system-aarch64 -L share -machine virt,highmem=off -accel kvm -cpu max -smp 1 -m 2048 \
 -drive if=pflash,format=raw,readonly=on,file=share/edk2-aarch64-code.fd \
 -drive if=pflash,format=raw,file=/data/local/tmp/vm/vars-v.fd \
 -device ramfb -display none -vnc :2 \
 -drive if=none,file=$DISK,format=qcow2,id=hd0,cache=unsafe \
 -device nvme,drive=hd0,serial=nvme0 -no-shutdown \
 -monitor tcp:127.0.0.1:4444,server=on,wait=off </dev/null >/data/local/tmp/vm/v.log 2>&1 &
sleep 5; echo \"pid=\$(pidof qemu-system-aarch64)\"
'" 2>&1 | tail -2

echo "===== 2) 等待 ${WAIT}s ====="
sleep "$WAIT"

echo "===== 3) 抓屏 ====="
adb -s "$S" forward tcp:4444 tcp:4444 >/dev/null 2>&1
python3 - "$WS" <<'PY'
import socket, time, sys
ws = sys.argv[1]
s = socket.create_connection(('127.0.0.1', 4444), timeout=8); s.settimeout(5)
time.sleep(0.4)
try: s.recv(65536)
except Exception: pass
s.sendall(b'screendump /data/local/tmp/vm/v.ppm\n'); time.sleep(2)
try: s.recv(65536)
except Exception: pass
s.close()
print('screendump sent')
PY
adb -s "$S" pull /data/local/tmp/vm/v.ppm "$WS/v.ppm" 2>&1 | tail -1

echo "===== 4) 转 PNG + 放大 + OCR ====="
cd "$WS" || exit 1
python3 - <<'PY'
import struct, zlib
def read_ppm(p):
    d=open(p,'rb').read(); parts=d.split(b'\n',3)
    w,h=map(int,parts[1].split()); return w,h,parts[3]
def upscale(w,h,px,k):
    out=bytearray()
    for y in range(h):
        row=px[y*w*3:(y+1)*w*3]; hrow=bytearray()
        for x in range(w):
            i=x*3; hrow += row[i:i+3]*k
        for _ in range(k): out += hrow
    return w*k,h*k,bytes(out)
def write_png(path,W,H,px):
    rows=b''.join(b'\x00'+px[y*W*3:(y+1)*W*3] for y in range(H))
    def ck(t,x): return struct.pack('>I',len(x))+t+x+struct.pack('>I',zlib.crc32(t+x)&0xffffffff)
    open(path,'wb').write(b'\x89PNG\r\n\x1a\n'+ck(b'IHDR',struct.pack('>IIBBBBB',W,H,8,2,0,0,0))+ck(b'IDAT',zlib.compress(rows,6))+ck(b'IEND',b''))
w,h,px = read_ppm('v.ppm')
write_png('v.png', w,h,px)
W,H,up = upscale(w,h,px,3)
write_png('v_x3.png', W,H,up)
# 统计
n=w*h; tot=0; nonblack=0
for i in range(0,len(px),3):
    v=px[i]+px[i+1]+px[i+2]; tot+=v
    if v>60: nonblack+=1
print('size %dx%d  mean=%d  nonblack=%.2f%%' % (w,h,tot//n,nonblack*100/n))
PY
echo "--- OCR (full, psm 6) ---"
tesseract v_x3.png - --psm 6 2>/dev/null | grep -v '^\s*$' | head -20
echo "--- OCR (psm 11 稀疏) ---"
tesseract v_x3.png - --psm 11 2>/dev/null | grep -v '^\s*$' | head -20
echo "===== done ====="