#!/bin/bash
# uup-download.sh —— 下载 UUP dump 的 Windows ARM64 全集并做 sha1 校验
#
# 用法：
#   ./uup-download.sh <build-id> <edition> <out-dir>
#   ./uup-download.sh c26ea327-dda7-4514-a29c-9100063d9e48 professional ~/winbuild
#
# 为什么不用 api.uupdump.net/get.php：
#   该端点对这个 build id 返回 {"error":"XML_PARSE_ERROR"}，必须走网页端点。
#
# 为什么不是 zip：
#   网页端点返回的是 aria2 清单（纯文本），三行一组：
#       http://...            <- URL（带 P1=<unix ts> 时效签名）
#         out=文件名
#         checksum=sha-1=...
#
# 时效：实测 URL 有效期约 6 小时。清单超过时效后整批 403（落地是 162 字节错误页），
#       所以每轮下载前都重新生成清单，并在有效期内用多线程一次下完。
set -u

BUILD_ID="${1:?usage: $0 <build-id> <edition> <out-dir>}"
EDITION="${2:-professional}"
BASE="${3:-$HOME/winbuild}"
DIR="$BASE/pkg"
URLS="$BASE/urls.txt"
MANIFEST="$BASE/manifest.tsv"

mkdir -p "$DIR" || exit 1
cd "$DIR" || exit 1

regen() {
    curl -sSL --insecure -m 120 -o "$URLS" \
      "https://uupdump.net/get.php?id=$BUILD_ID&pack=en-us&edition=$EDITION&aria2=2" || return 1
    grep -c '^http' "$URLS"
}

mkmanifest() {
    python3 - "$URLS" "$MANIFEST" <<'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
items, cur = [], {}
for ln in open(src).read().splitlines():
    ln = ln.strip()
    if ln.startswith('http'):
        if cur.get('url'): items.append(cur)
        cur = {'url': ln}
    elif ln.startswith('out='):
        cur['out'] = ln[4:].strip()
    elif ln.startswith('checksum=sha-1='):
        cur['sha1'] = ln.split('sha-1=')[1].strip()
if cur.get('url'): items.append(cur)
with open(dst, 'w') as f:
    for it in items:
        f.write('%s\t%s\t%s\n' % (it['url'], it.get('out', ''), it.get('sha1', '')))
print('manifest items =', len(items))
PYEOF
}

need_list() {
    : > "$BASE/need.txt"
    while IFS=$'\t' read -r url out sha1; do
        [ -z "$out" ] && continue
        if [ -f "$out" ] && [ -n "$sha1" ] && [ "$(sha1sum "$out" | cut -d' ' -f1)" = "$sha1" ]; then
            continue
        fi
        [ -f "$out" ] && rm -f "$out"
        printf '%s\n  out=%s\n  dir=%s\n\n' "$url" "$out" "$DIR" >> "$BASE/need.txt"
    done < "$MANIFEST"
    grep -c '^http' "$BASE/need.txt" 2>/dev/null || echo 0
}

for round in 1 2 3 4 5; do
    echo "===== round $round ====="
    regen || { echo "regen failed"; sleep 10; continue; }
    mkmanifest
    n=$(need_list)
    echo "[round $round] need = $n"
    [ "$n" = "0" ] && break
    aria2c \
      --input-file="$BASE/need.txt" \
      --continue=true \
      --max-concurrent-downloads=6 \
      --max-connection-per-server=4 \
      --split=4 \
      --min-split-size=8M \
      --file-allocation=none \
      --auto-file-renaming=false \
      --allow-overwrite=true \
      --retry-wait=3 --max-tries=3 \
      --timeout=60 --connect-timeout=20 \
      --check-certificate=false \
      --console-log-level=warn --summary-interval=30 --download-result=hide
    echo "[round $round] aria2 rc=$?"
    sleep 3
done

echo "===== verify ====="
bad=0; ok=0
while IFS=$'\t' read -r url out sha1; do
    [ -z "$out" ] && continue
    if [ ! -f "$out" ]; then echo "MISSING $out"; bad=$((bad+1)); continue; fi
    if [ -n "$sha1" ] && [ "$(sha1sum "$out" | cut -d' ' -f1)" != "$sha1" ]; then
        echo "HASHBAD $out"; bad=$((bad+1)); continue
    fi
    ok=$((ok+1))
done < "$MANIFEST"
echo "VERIFY ok=$ok bad=$bad"
du -sh "$DIR"
