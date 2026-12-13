#!/bin/bash
# adbconn.sh —— 自动发现并连接 xaga（IBAYUOMJ9LHQFI4D），输出可用的 serial
# 用法：S=$(bash adbconn.sh)  ; adb -s "$S" shell ...
set -u

TARGET_SN="IBAYUOMJ9LHQFI4D"

# 1) 已有可用设备就直接用
for d in $(adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}'); do
  sn=$(adb -s "$d" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n')
  if [ "$sn" = "$TARGET_SN" ]; then echo "$d"; exit 0; fi
done

# 2) 用 mDNS 找
for attempt in 1 2 3; do
  adb mdns services 2>/dev/null | grep "$TARGET_SN" | awk '{print $NF}' | while read -r hp; do
    [ -z "$hp" ] && continue
    adb connect "$hp" >/dev/null 2>&1
  done
  sleep 2
  for d in $(adb devices 2>/dev/null | awk 'NR>1 && $2=="device"{print $1}'); do
    sn=$(adb -s "$d" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n')
    if [ "$sn" = "$TARGET_SN" ]; then echo "$d"; exit 0; fi
  done
  sleep 3
done

# 3) 扫网段找候选 IP，逐个试常见无线调试端口
for ip in $(seq 1 254 | xargs -P 64 -I{} sh -c 'ping -n 1 -w 200 192.168.31.{} >/dev/null 2>&1 && echo 192.168.31.{}' 2>/dev/null); do
  for port in 39511 45611 34447 5555; do
    r=$(adb connect "$ip:$port" 2>&1 | tail -1)
    case "$r" in
      *connected*)
        sleep 1
        sn=$(adb -s "$ip:$port" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n')
        if [ "$sn" = "$TARGET_SN" ]; then echo "$ip:$port"; exit 0; fi
        adb disconnect "$ip:$port" >/dev/null 2>&1
        ;;
    esac
  done
done

echo "NOT_FOUND" >&2
exit 1