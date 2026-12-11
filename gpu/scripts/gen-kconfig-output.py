#!/usr/bin/env python3
"""
gen-kconfig-output.py —— 手工从 .config 生成 kconfig 产物

用途：
  在没有 flex/bison（无法构建 scripts/kconfig/conf）时，
  直接生成 syncconfig 应该产出的文件，跳过 kconfig 工具。

生成：
  include/config/auto.conf
  include/config/auto.conf.cmd
  include/config/tristate.conf
  include/generated/autoconf.h
  include/generated/rustc_cfg   （空，5.10 不需要但无害）

用法：
  python3 gen-kconfig-output.py <内核源码目录>
"""
import os
import re
import sys


def parse_config(path):
    """解析 .config，返回 [(key, kind, value)]。
    kind: 'y' | 'm' | 'str' | 'int' | 'unset'
    """
    entries = []
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line:
                continue
            m = re.match(r"^# (CONFIG_\w+) is not set$", line)
            if m:
                entries.append((m.group(1), "unset", None))
                continue
            m = re.match(r"^(CONFIG_\w+)=(.*)$", line)
            if not m:
                continue
            key, val = m.group(1), m.group(2)
            if val == "y":
                entries.append((key, "y", None))
            elif val == "m":
                entries.append((key, "m", None))
            elif val.startswith('"'):
                entries.append((key, "str", val))
            else:
                entries.append((key, "int", val))
    return entries


def gen_auto_conf(entries):
    """生成 include/config/auto.conf（make 变量形式）。"""
    out = ["# Automatically generated file; DO NOT EDIT.",
           "# Linux Kernel Configuration", ""]
    for key, kind, val in entries:
        if kind == "unset":
            out.append(f"# {key} is not set")
        elif kind == "y":
            out.append(f"{key}=y")
        elif kind == "m":
            out.append(f"{key}=m")
        else:
            out.append(f"{key}={val}")
    return "\n".join(out) + "\n"


def gen_tristate(entries):
    """生成 include/config/tristate.conf。"""
    out = ["# Automatically generated file; DO NOT EDIT.", ""]
    for key, kind, val in entries:
        if kind in ("y", "m"):
            out.append(f"{key}={kind}")
    return "\n".join(out) + "\n"


def gen_autoconf_h(entries):
    """生成 include/generated/autoconf.h（C 头形式）。"""
    out = ["/* Automatically generated file; DO NOT EDIT. */",
           "/* Linux Kernel Configuration */", ""]
    for key, kind, val in entries:
        if kind == "unset":
            out.append(f"/* #undef {key} */")
        elif kind == "y":
            out.append(f"#define {key} 1")
        elif kind == "m":
            out.append(f"#define {key}_MODULE 1")
        else:
            out.append(f"#define {key} {val}")
    return "\n".join(out) + "\n"


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    ksrc = sys.argv[1]

    cfg = os.path.join(ksrc, ".config")
    if not os.path.isfile(cfg):
        print(f"错误: 找不到 {cfg}")
        return 1

    entries = parse_config(cfg)
    print(f"解析 {cfg}: {len(entries)} 项")

    # include/config/
    inc_cfg = os.path.join(ksrc, "include", "config")
    os.makedirs(inc_cfg, exist_ok=True)

    auto_conf = os.path.join(inc_cfg, "auto.conf")
    with open(auto_conf, "w", encoding="utf-8", newline="\n") as f:
        f.write(gen_auto_conf(entries))
    print(f"写入 {auto_conf}")

    tristate = os.path.join(inc_cfg, "tristate.conf")
    with open(tristate, "w", encoding="utf-8", newline="\n") as f:
        f.write(gen_tristate(entries))
    print(f"写入 {tristate}")

    # auto.conf.cmd —— make 的依赖文件。写成只依赖 .config，
    # 并让它的时间戳比 auto.conf 旧（先写它）
    cmd = os.path.join(inc_cfg, "auto.conf.cmd")
    with open(cmd, "w", encoding="utf-8", newline="\n") as f:
        f.write(f"include/config/auto.conf: \\\n  $(KCONFIG_CONFIG)\n")
    print(f"写入 {cmd}")

    # include/generated/
    inc_gen = os.path.join(ksrc, "include", "generated")
    os.makedirs(inc_gen, exist_ok=True)

    autoconf = os.path.join(inc_gen, "autoconf.h")
    with open(autoconf, "w", encoding="utf-8", newline="\n") as f:
        f.write(gen_autoconf_h(entries))
    print(f"写入 {autoconf}")

    # 确保 auto.conf 比 .config 和 .cmd 都新（防止 make 重新生成）
    now = os.path.getmtime(cfg) + 10
    for p in (cmd, auto_conf):
        os.utime(p, (now, now))
    print("时间戳已调整（auto.conf 最新）")

    # 统计
    n_y = sum(1 for _, k, _ in entries if k == "y")
    n_m = sum(1 for _, k, _ in entries if k == "m")
    n_unset = sum(1 for _, k, _ in entries if k == "unset")
    print(f"\n统计: =y {n_y}  =m {n_m}  未设置 {n_unset}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
