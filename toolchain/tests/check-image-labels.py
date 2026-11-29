#!/usr/bin/env python3
"""比对**镜像 LABEL 里的宿主前提**与**前提清单**（task 3.3）。

单一来源：toolchain/docs/fnos-docker-prereqs.md 的表格最后一列（镜像 LABEL）。
镜像侧：docker inspect <image> --format '{{json .Config.Labels}}'。

不一致（缺条目 / 多条目 / 值不同）→ 非零退出并列出差异 ✓。
"""
import json
import os
import re
import subprocess
import sys

PREREQ_DOC = "toolchain/docs/fnos-docker-prereqs.md"
ROW_RE = re.compile(r"^\|\s*([a-z_]+)\s*\|\s*(硬性|软性)\s*\|")


def expected_labels(path):
    """从前提清单里抽出"镜像 LABEL"列（形如 org.fnos.docker.requires.x=y ✓）。"""
    out = {}
    with open(path, "r", encoding="utf-8") as fh:
        for line in fh:
            m = ROW_RE.match(line.strip())
            if not m:
                continue
            cols = [c.strip() for c in line.strip().strip("|").split("|")]
            if len(cols) < 5:
                continue
            label = cols[4]
            if "=" not in label:
                continue
            out[label] = m.group(1)
    return out


def docker_inspect_labels(image):
    """取镜像的 Labels ✓（非 root 时走 sudo -n ✓ —— docker socket 通常要 root ✓）。"""
    if os.geteuid() != 0:
        cmd = ["sudo", "-n", "docker", "inspect", image, "--format", "{{json .Config.Labels}}"]
    else:
        cmd = ["docker", "inspect", image, "--format", "{{json .Config.Labels}}"]
    raw = subprocess.check_output(cmd, stderr=subprocess.STDOUT).decode("utf-8", "replace").strip()
    return json.loads(raw or "{}")


def main():
    if len(sys.argv) < 2:
        print("用法: check-image-labels.py <image>")
        return 2
    image = sys.argv[1]

    try:
        exp = expected_labels(PREREQ_DOC)
    except OSError as exc:
        print("!! 读不到 %s：%s" % (PREREQ_DOC, exc))
        return 2

    try:
        labels = docker_inspect_labels(image)
    except subprocess.CalledProcessError as exc:
        print("!! docker inspect 失败：%s" % exc.output.decode("utf-8", "replace").strip())
        return 2
    except Exception as exc:
        print("!! docker inspect 失败：%s" % exc)
        return 2

    actual = {k: v for k, v in labels.items() if k.startswith("org.fnos.docker.requires.")}
    # 清单里记的是 "key=value" 形态；镜像里是 {key: value} → 拼成同样的形态再比集合 ✓
    act_set = {"%s=%s" % (k, v) for k, v in actual.items()}

    exp_keys = set(exp)
    act_keys = act_set
    missing = sorted(exp_keys - act_keys)
    extra = sorted(act_keys - exp_keys)

    bad = False
    if missing:
        bad = True
        print("  缺失：%s" % ", ".join(missing))
    if extra:
        bad = True
        print("  多余：%s" % ", ".join(extra))

    print()
    print("== 镜像前提元数据 vs 前提清单：清单 %d 条，镜像 %d 条" % (len(exp_keys), len(act_keys)))
    if bad:
        print("== 失败：镜像 LABEL 与 %s 不一致" % PREREQ_DOC)
        return 1
    print("== 一致 ✓")
    return 0


if __name__ == "__main__":
    sys.exit(main())
