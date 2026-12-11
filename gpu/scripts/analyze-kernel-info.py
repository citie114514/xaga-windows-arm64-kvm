#!/usr/bin/env python3
"""
analyze-kernel-info.py —— 分析 collect-kernel-info.sh 的输出，给出方案建议。

用法：
    python gpu/scripts/analyze-kernel-info.py kernel-info.txt

判断逻辑按「阻力从小到大」排列，一旦命中就给出对应方案。
"""
import re
import sys


def load(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError as exc:
        print(f"读不了 {path}: {exc}")
        sys.exit(1)


def section(text, name):
    """取出某个 ===== 段落的内容。

    段落标题形如 `===== 2. 关键配置（从 /proc/config.gz） =====`，
    调用时只需给出前缀（如 "2." 或 "关键配置"），按前缀模糊匹配。
    """
    # 抓所有段落头，找到以 name 开头（或包含 name）的那个
    headers = [(m.start(), m.end(), m.group(1))
               for m in re.finditer(r"^===== (.+?) =====$", text, re.M)]
    for idx, (start, end, title) in enumerate(headers):
        if title.startswith(name) or name in title:
            body_end = headers[idx + 1][0] if idx + 1 < len(headers) else len(text)
            return text[end:body_end]
    return ""


def kv(block, key):
    m = re.search(rf"^{re.escape(key)}=(.+)$", block, re.M)
    return m.group(1).strip() if m else None


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    text = load(sys.argv[1])

    print("=" * 66)
    print("udmabuf 方案可行性分析")
    print("=" * 66)

    verdicts = []   # (优先级, 方案名, 说明)

    # ---------- 内核身份 ----------
    ver = ""
    m = re.search(r"Linux version (\S+)", text)
    if m:
        ver = m.group(1)
        print(f"\n内核版本：{ver}")

    # ---------- 1. udmabuf.ko 是否已存在 ----------
    s4 = section(text, "4.")
    if "udmabuf.ko 已存在" in s4:
        vm = kv(s4, "vermagic")
        verdicts.append((
            1, "直接加载现成的 udmabuf.ko",
            f"模块已在 /vendor/lib/modules/ 里。vermagic={vm or '未知'}。"
            "只需 insmod 即可，不需要编译。"
        ))

    # ---------- 2. 配置项 ----------
    s2 = section(text, "2.")
    cfg = {}
    for line in s2.splitlines():
        if line.startswith("CONFIG_") and "=" in line:
            k, v = line.split("=", 1)
            cfg[k] = v
        elif line.startswith("# CONFIG_") and "is not set" in line:
            cfg[line.split()[1]] = "n"

    modversions = cfg.get("CONFIG_MODVERSIONS", "?")
    sig_force = cfg.get("CONFIG_MODULE_SIG_FORCE", "?")
    btf = cfg.get("CONFIG_DEBUG_INFO_BTF", "?")
    udmabuf_cfg = cfg.get("CONFIG_UDMABUF", "?")

    print(f"CONFIG_UDMABUF          = {udmabuf_cfg}")
    print(f"CONFIG_MODVERSIONS      = {modversions}")
    print(f"CONFIG_MODULE_SIG_FORCE = {sig_force}")
    print(f"CONFIG_DEBUG_INFO_BTF   = {btf}")

    if udmabuf_cfg in ("y", "m"):
        verdicts.append((
            1, "内核已支持 udmabuf",
            f"CONFIG_UDMABUF={udmabuf_cfg}，不需要任何改动。"
            "直接检查 /dev/udmabuf 是否可访问。"
        ))

    # ---------- 3. BTF ----------
    s7 = section(text, "7.")
    has_btf = "BTF 可用" in s7

    # ---------- 4. 符号 ----------
    s8 = section(text, "8.")
    ok = len(re.findall(r"^OK\s", s8, re.M))
    miss = re.findall(r"^MISS\s+(\S+)", s8, re.M)
    print(f"\nudmabuf 所需符号：{ok} 个存在，{len(miss)} 个缺失")
    if miss:
        print(f"  缺失：{', '.join(miss)}")

    # ---------- 5. 模块目录 ----------
    s3 = section(text, "3.")
    virtio_mods = re.findall(r"^(virtio[\w.-]*\.ko)$", s3, re.M)
    if virtio_mods:
        print(f"\nvirtio 模块：{', '.join(virtio_mods)}")

    # ---------- 结论 ----------
    if miss:
        verdicts.append((
            5, "符号缺失 —— 模块路线可能不可行",
            f"缺 {len(miss)} 个符号：{', '.join(miss)}。"
            "需要检查是否只是名字不同，或者改用其他方案。"
        ))
    elif ok >= 10:
        if modversions == "y":
            detail = (
                "MODVERSIONS=y，需要符号 CRC。"
                + ("BTF 可用，可用 bpftool 导出结构体作为头文件。" if has_btf
                   else "BTF 不可用，头文件需从源码包获取。")
                + " CRC 可从现有 .ko 的 __versions 段反查。"
            )
            verdicts.append((2, "自己编 udmabuf.ko（需解决 CRC + 头文件）", detail))
        else:
            verdicts.append((
                1, "自己编 udmabuf.ko（条件宽松）",
                f"MODVERSIONS={modversions}，只需 vermagic 匹配，"
                "可用 LOCALVERSION 伪造。这是最容易的一条路。"
            ))

    if sig_force == "y":
        verdicts.append((
            9, "注意：MODULE_SIG_FORCE=y",
            "模块必须签名才能加载，难度显著上升。"
        ))

    # ---------- 输出 ----------
    print("\n" + "=" * 66)
    if not verdicts:
        print("信息不足，无法判断。请确认脚本完整执行。")
        return 1

    verdicts.sort(key=lambda x: x[0])
    print("建议方案（按可行性排序）：\n")
    for i, (_, name, detail) in enumerate(verdicts, 1):
        print(f"{i}. {name}")
        print(f"   {detail}\n")

    print("=" * 66)
    return 0


if __name__ == "__main__":
    sys.exit(main())
