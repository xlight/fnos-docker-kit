#!/bin/sh
# fnOS Docker 启动契约的**静态断言**（防回归）
#
# 断言（task 1.6）：
#   1. CI 的 docker import 的 ENTRYPOINT 指向 wrapper，且带"wrapper 不可用 → 回退 systemd"
#   2. 公开清单含新资产（wrapper / inotify helper / bats 用例 / shims / 前提清单）
#   3. 部署脚本与 compose **不覆盖**入口（覆盖即回归）
#   4. 前提清单（单一来源）里每条"怎么补"文案都是 wrapper 输出的逐字子串
#   5. CI 写入的镜像 LABEL 集合 == 前提清单里的 LABEL 集合
#
# 用法: bash toolchain/tests/startup-contract-static-test.sh
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT" || exit 1

WRAPPER="toolchain/assets/fnos-docker-entry"
CI="toolchain/ci-public/public-ci.yml"
# 公开树把 workflow 映射到 .github/workflows/；私有树仍保留 ci-public 源文件 ✓
[ -f "$CI" ] || CI=".github/workflows/public-ci.yml"
COMPOSE="toolchain/fnos_docker_compose.yml"
DEPLOY="scripts/fnos_deploy_docker.sh"
MANIFEST="toolchain/public-manifest.txt"
PREREQS="toolchain/docs/fnos-docker-prereqs.md"

fails=0
ok()   { echo "  PASS: $1"; }
bad()  { echo "  FAIL: $1"; fails=$((fails+1)); }

echo "== [1] CI import 的 ENTRYPOINT 指向 wrapper（含 fallback） =="
# shellcheck disable=SC2016  # 下面按字面量匹配 workflow 里的 'ENTRYPOINT $entrypoint'
if grep -q 'ENTRYPOINT \$entrypoint' "$CI"; then
  ok "CI 用变量拼 ENTRYPOINT"
else
  bad "CI 未用变量拼 ENTRYPOINT（找不到 ENTRYPOINT \$entrypoint）"
fi
if grep -q 'entrypoint=.\["/bin/sh","-c","if \[ -x /usr/local/sbin/fnos-docker-entry \]; then exec /usr/local/sbin/fnos-docker-entry' "$CI"; then
  ok "ENTRYPOINT 走 wrapper（/usr/local/sbin/fnos-docker-entry）"
else
  bad "ENTRYPOINT 未指向 wrapper"
fi
if grep -qF 'exec /lib/systemd/systemd \"$@\"' "$CI"; then
  ok "wrapper 不可用时回退直接 systemd"
else
  bad "缺少 wrapper → systemd 的回退分支"
fi
if grep -qF 'if [ -x /usr/local/sbin/fnos-docker-entry ]' "$CI"; then
  ok "回退靠'先判 -x 再 exec'（POSIX：exec 失败会直接退出 shell，不能写成 exec A || fallback ✗）"
else
  bad "入口 launcher 未用'先判 -x 再 exec'的写法"
fi
if grep -q 'entrypoint_mode' "$CI"; then
  ok "过渡开关 entrypoint_mode 存在（可产出仍直接 systemd 的镜像）"
else
  bad "缺少过渡开关 entrypoint_mode"
fi

echo "== [2] 公开清单含新资产 =="
for f in toolchain/assets/fnos-docker-entry \
         toolchain/assets/fnos-inotify-check \
         toolchain/tests/startup-precheck-test.bats \
         toolchain/tests/test_helper.bash \
         toolchain/tests/shims/fake-systemd \
         toolchain/tests/shims/fake-inotify-check \
         toolchain/tests/run.sh \
         toolchain/tests/startup-contract-static-test.sh \
         toolchain/docs/fnos-docker-prereqs.md; do
  if grep -qxF "$f" "$MANIFEST"; then
    ok "清单含 $f"
  else
    bad "清单缺 $f"
  fi
done

echo "== [3] 部署脚本与 compose 不覆盖入口 =="
# 注意：部署脚本里那条 `docker run --rm --entrypoint /bin/sh` 是**镜像探针**（一次性查镜像信息）✓
#       → 显式排除，避免误报；被禁的是**容器启动**时覆盖入口 ✓
probe_hits=$(grep -nE '^[[:space:]]*--entrypoint[[:space:]]' "$DEPLOY" \
             | grep -vE 'docker run --rm --entrypoint /bin/sh' || true)
if [ -n "$probe_hits" ]; then
  bad "部署脚本仍显式 --entrypoint（会绕开自检）：$(printf '%s' "$probe_hits" | tr '\n' ' ')"
else
  ok "部署脚本未覆盖入口（镜像探针除外）"
fi
if grep -nE '^[[:space:]]*entrypoint:' "$COMPOSE" >/dev/null 2>&1; then
  bad "compose 仍写 entrypoint:（会绕开自检）：$(grep -nE '^[[:space:]]*entrypoint:' "$COMPOSE" | tr '\n' ' ')"
else
  ok "compose 未覆盖入口"
fi

echo "== [4] 前提清单的'怎么补'文案 ⊆ wrapper 输出文案 =="
awk -F'|' '/^\| [a-z_]+ \| (硬性|软性) \|/ { gsub(/^ +| +$/, "", $5); print $5 }' "$PREREQS" > /tmp/fnos-prereq-hints.$$
n_hints=0
while IFS= read -r hint; do
  [ -n "$hint" ] || continue
  n_hints=$((n_hints+1))
  if grep -qF -- "$hint" "$WRAPPER"; then
    ok "wrapper 含文案：$hint"
  else
    bad "wrapper 缺文案：$hint"
  fi
done < /tmp/fnos-prereq-hints.$$
rm -f /tmp/fnos-prereq-hints.$$
[ "$n_hints" -gt 0 ] || bad "前提清单里没解析出任何'怎么补'文案"

echo "== [5] 镜像 LABEL 集合 == 前提清单 LABEL 集合 =="
awk -F'|' '/^\| [a-z_]+ \| (硬性|软性) \|/ { gsub(/^ +| +$/, "", $6); print $6 }' "$PREREQS" \
  | sort > /tmp/fnos-prereq-labels.$$
grep -o 'org\.fnos\.docker\.requires\.[a-z_]*=[A-Za-z0-9_,-]*' "$CI" \
  | sort -u > /tmp/fnos-ci-labels.$$
if diff -u /tmp/fnos-prereq-labels.$$ /tmp/fnos-ci-labels.$$ > /tmp/fnos-label-diff.$$ 2>&1; then
  ok "LABEL 集合一致（$(wc -l < /tmp/fnos-ci-labels.$$ | tr -d ' ') 条）"
else
  bad "LABEL 集合与前提清单不一致："
  sed 's/^/      /' /tmp/fnos-label-diff.$$
fi
rm -f /tmp/fnos-prereq-labels.$$ /tmp/fnos-ci-labels.$$ /tmp/fnos-label-diff.$$

echo
if [ "$fails" = 0 ]; then
  echo "STATIC: PASS"
  exit 0
fi
echo "STATIC: FAIL（$fails 项）"
exit 1
