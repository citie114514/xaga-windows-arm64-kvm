#!/bin/sh
# 一键启动「带可视桌面 + 硬件 GL」的 xaga 虚拟机
#
#   sh start-gpu-vm.sh
#
# 做完这些事：
#   1. 用 vrend(virgl) + Mali GLES 启动 QEMU（KVM 加速）
#   2. 等 guest SSH 就绪
#   3. 在 guest 里拉起 Xorg（modesetting 直驱 virtio-gpu）+ x11vnc
#   4. 打印 VNC 连接方式
#
# 前置（已在本机配好，换机需重做）：
#   - /data/local/tmp/qemu-a64、/data/local/tmp/venus、/data/local/tmp/vm/u2510.raw
#   - guest 里装好：libgl1-mesa-dri libegl1 libgles2 xserver-xorg-core
#                   xserver-xorg-video-modesetting x11vnc mesa-utils
set -e
S="${SERIAL:-192.168.31.26:44917}"
KEY="${SSH_KEY:-C:/Users/citie/.ssh/id_ed25519}"
PORT=2234

echo "== 1. 启动虚拟机（vrend + Mali GLES, KVM）=="
adb connect "$S" >/dev/null 2>&1 || true
adb -s "$S" push boot-virgl-kvm.sh /data/local/tmp/boot-virgl-kvm.sh >/dev/null
adb -s "$S" shell "su -c 'for p in \$(pidof qemu-system-aarch64); do kill -9 \$p; done; sleep 2; sh /data/local/tmp/boot-virgl-kvm.sh'"

echo "== 2. 等 SSH =="
i=0
while [ $i -lt 20 ]; do
    sleep 3
    if ssh -i "$KEY" -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
           -o ConnectTimeout=5 -o BatchMode=yes ubuntu@127.0.0.1 'echo ok' 2>/dev/null | grep -q ok; then
        echo "   SSH 就绪"
        break
    fi
    i=$((i+1))
done
[ $i -ge 20 ] && { echo "   SSH 超时"; exit 1; }

echo "== 3. guest 里拉起 Xorg + x11vnc =="
ssh -i "$KEY" -p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null ubuntu@127.0.0.1 '
sudo pkill -x Xvfb 2>/dev/null || true
pgrep -x Xorg >/dev/null || sudo setsid Xorg :0 -noreset -nolisten tcp >/tmp/xorg.log 2>&1 &
sleep 5
pgrep -x x11vnc >/dev/null || sudo setsid x11vnc -display :0 -forever -nopw -shared -rfbport 5901 >/tmp/vnc.log 2>&1 &
sleep 2
pgrep -x glxgears >/dev/null || sudo nohup env DISPLAY=:0 glxgears >/dev/null 2>&1 </dev/null &
sleep 3
echo "   GL renderer: $(DISPLAY=:0 glxinfo -B 2>/dev/null | grep "OpenGL renderer" | head -1)"
'

echo "== 4. 端口转发 =="
adb -s "$S" forward --remove tcp:$PORT 2>/dev/null || true
adb -s "$S" forward tcp:$PORT tcp:$PORT >/dev/null
adb -s "$S" forward --remove tcp:5901 2>/dev/null || true
adb -s "$S" forward tcp:5901 tcp:5901 >/dev/null

echo
echo "完成。VNC 连： 127.0.0.1:5901  （无密码）"
echo "  SSH：       ssh -i $KEY -p $PORT ubuntu@127.0.0.1"
echo "  抓图：      python vncsnap.py 127.0.0.1 5901 shot.png"
