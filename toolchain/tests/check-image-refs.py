#!/usr/bin/env python3
"""校验公开内容里出现的镜像引用在 Docker Hub 上**真实存在**（task 3.1 / 3.2）。

扫描面是**显式清单**（不做全仓正则 → 否则历史版本号与示例文本会误报 ✓）：
    toolchain/fnos_docker_compose.yml     （image: 引用）
    toolchain/README.public.md            （docker run <repo>:<tag>）
    toolchain/docs/public-usage.md        （docker run <repo>:<tag>）

失败语义（task 3.2）：
    * 404（确定不存在）→ 失败并点名 ✓
    * 查不到（网络/限流/5xx）→ **告警但不误判** ✓（外网抖动不能变成"放行不可用引用"，
      也不能让发布因瞬时抖动频繁失败 ✓）

退出码：0 = 全部通过（或仅告警）；1 = 存在确定不存在的引用。
"""
import os
import re
import sys
import urllib.error
import urllib.request

FILES = [
    "toolchain/fnos_docker_compose.yml",
    "toolchain/README.public.md",
    "toolchain/docs/public-usage.md",
]

# 公开树把 toolchain/README.public.md 映射成根 README.md（见 public-manifest.txt）✓
# → 私有树/公开树两种布局都要能跑 ✓
def _resolve(path):
    if os.path.isfile(path):
        return path
    alt = {"toolchain/README.public.md": "README.md"}.get(path)
    return alt if alt and os.path.isfile(alt) else path


FILES = [_resolve(p) for p in FILES]

# <repo>:<tag>，repo 允许命名空间前缀（字母数字、_、-、/）
# 前面不允许是 / 或路径字符 → 排除 "-v /sys/fs/cgroup:/sys/fs/cgroup:rw" 这类挂载参数 ✓
# （不能排除 '-'：compose 的 "${FNOS_DOCKER_IMAGE:-xlight/...:tag}" 里 '-' 是合法前缀 ✓）
REF_RE = re.compile(r"(?<![/\w.])([a-z0-9][a-z0-9._-]*/[a-z0-9][a-z0-9._-]*):([A-Za-z0-9._-]+)\b")

HUB = "https://hub.docker.com/v2/repositories/{repo}/tags/{tag}"


def extract_refs(path):
    """按**上下文**抽取镜像引用（task 3.1）：
      * compose：只取 `image:` 行 ✓
      * 文档：只取 `docker run` / `docker pull` 行 ✓
    → 不做全仓正则（历史版本号、示例文本不会误报 ✓）
    """
    refs = []
    try:
        with open(path, "r", encoding="utf-8") as fh:
            lines = fh.readlines()
    except OSError as exc:
        print("!! 读不到 %s：%s" % (path, exc))
        return None

    for lineno, line in enumerate(lines, 1):
        candidates = []
        if path.endswith((".yml", ".yaml")):
            m = re.match(r"^\s*image:\s*(\S+)", line)
            if m:
                candidates.append(m.group(1))
        else:
            # 文档里 `docker run` 常是多行命令 → 收集到空行为止的一段 ✓
            if "docker run" in line or "docker pull" in line:
                chunk = [line]
                for cont in lines[lineno:]:
                    if not cont.strip():
                        break
                    chunk.append(cont)
                candidates.append("".join(chunk))
        for text in candidates:
            for m in REF_RE.finditer(text):
                refs.append((m.group(1), m.group(2), path, lineno, line.strip()))
    return refs


def check(repo, tag):
    """返回 (状态, 说明)；状态 ∈ exists / missing / unknown"""
    url = HUB.format(repo=repo, tag=tag)
    req = urllib.request.Request(url, headers={"User-Agent": "fnos-public-ci"})
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            if resp.status == 200:
                return "exists", "Hub 上存在"
            return "unknown", "HTTP %s" % resp.status
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            return "missing", "HTTP 404（确定不存在）"
        return "unknown", "HTTP %s" % exc.code
    except Exception as exc:  # 网络抖动/DNS/超时 → unknown（告警，不误判）
        return "unknown", "查询失败：%s" % exc


def main():
    all_refs = []
    for path in FILES:
        refs = extract_refs(path)
        if refs is None:
            return 1
        all_refs.extend(refs)

    # 去重（同一 repo:tag 只查一次）
    seen = {}
    for repo, tag, path, lineno, line in all_refs:
        seen.setdefault((repo, tag), []).append((path, lineno))

    missing = []
    unknown = []
    for (repo, tag), places in sorted(seen.items()):
        status, detail = check(repo, tag)
        where = ", ".join("%s:%d" % (p, n) for p, n in places)
        if status == "exists":
            print("  OK      %s:%s（%s）" % (repo, tag, where))
        elif status == "missing":
            print("  MISSING %s:%s —— %s（%s）" % (repo, tag, detail, where))
            missing.append("%s:%s" % (repo, tag))
        else:
            print("  WARN    %s:%s —— %s（%s；按'查不到'处理，不误判为无效）"
                  % (repo, tag, detail, where))
            unknown.append("%s:%s" % (repo, tag))

    print()
    print("== 镜像引用校验：%d 个引用，确定不存在 %d 个，查不到 %d 个"
          % (len(seen), len(missing), len(unknown)))
    if missing:
        print("== 失败：以下引用在 Hub 上不存在：%s" % ", ".join(missing))
        print("   （请改用真实存在的 tag；或先发布该 tag）")
        return 1
    if unknown:
        print("== 告警：%d 个引用因网络原因查不到（不判失败；请人工确认）" % len(unknown))
    print("== 通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
