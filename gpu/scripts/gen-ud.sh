#!/bin/bash
# 生成 cloud-init user-data：装包 + 编译 fencetest + 跑诊断 + 输出到串口
set -e
B64=$(cat /tmp/ft.b64)
OUT=/mnt/c/Users/citie/xaga-windows-arm64-kvm/gpu/cloudinit/user-data
KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBkOcAXUaSPCsK3/nAyO8oenhXvUY0DWe2AcsqhSFUlU citie@DESKTOP-20250628'

cat > "$OUT" <<EOF
#cloud-config
password: ubuntu
chpasswd: { expire: False }
ssh_pwauth: True
disable_root: False
ssh_authorized_keys:
  - $KEY

runcmd:
  - [ sh, -c, "mkdir -p /home/ubuntu/.ssh /root/.ssh; echo '$KEY' > /home/ubuntu/.ssh/authorized_keys; cp /home/ubuntu/.ssh/authorized_keys /root/.ssh/authorized_keys; chown -R ubuntu:ubuntu /home/ubuntu/.ssh; chmod 700 /home/ubuntu/.ssh /root/.ssh; chmod 600 /home/ubuntu/.ssh/authorized_keys /root/.ssh/authorized_keys; echo KEY_OK > /dev/ttyS0" ]
  - [ sh, -c, "export DEBIAN_FRONTEND=noninteractive; (apt-get -o Acquire::ForceIPv4=true update && apt-get -o Acquire::ForceIPv4=true install -y mesa-vulkan-drivers vulkan-tools gcc libvulkan-dev) >/tmp/apt.log 2>&1; echo APT_EXIT=\$? > /dev/ttyS0; grep -E '^E:|Unable' /tmp/apt.log | head -5 > /dev/ttyS0" ]
  - [ sh, -c, "echo '$B64' | base64 -d > /tmp/fencetest.c; gcc -O2 -o /tmp/fencetest /tmp/fencetest.c -lvulkan 2>/tmp/cc.log; echo BUILD_EXIT=\$? > /dev/ttyS0; head -5 /tmp/cc.log > /dev/ttyS0" ]
  - [ sh, -c, "echo '=== ICD ===' > /dev/ttyS0; ls -l /usr/share/vulkan/icd.d/ > /dev/ttyS0 2>&1; echo '=== RUN VN_DEBUG=init,result ===' > /dev/ttyS0; VN_DEBUG=init,result VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/virtio_icd.json /tmp/fencetest > /tmp/ft.out 2>&1; echo RUN_EXIT=\$? > /dev/ttyS0; cat /tmp/ft.out > /dev/ttyS0; echo '=== END ===' > /dev/ttyS0" ]
EOF

echo "written: $OUT"
wc -c "$OUT"
