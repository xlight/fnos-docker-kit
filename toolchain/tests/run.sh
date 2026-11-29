#!/usr/bin/env bash
# 公开测试的**统一入口**（design D11 / task 4.6）
#
# CI 与本地都调它 ✓（社区 OMES 的 tests/run.sh 单一入口模式 ✓）。
# 任何一步失败 → 非零退出 ✓（缺任一项 MUST 非零退出 ✓）。
#
# 用法:
#   bash toolchain/tests/run.sh              # 单元/静态回归（不需 docker、不需 privileged）
#   bash toolchain/tests/run.sh --with-e2e   # 再跑实跑验收（需 docker；部分步骤需 cgroup 写权限）
#
# 环境变量:
#   BATS            bats-core 可执行文件路径（默认从 PATH 找）
#   E2E_BASE_IMAGE  实跑用的底座镜像（默认 xlight/fnos-dockermode:latest）
#   E2E_IMAGE       实跑用的自检镜像名（默认 fnos-startup-e2e:local）
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
cd "$REPO" || exit 1

WITH_E2E=0
[ "${1:-}" = "--with-e2e" ] && WITH_E2E=1

fails=0
step() { echo; echo "=============================================================="; echo "== $*"; echo "=============================================================="; }
record() { if [ "$1" -eq 0 ]; then echo "== OK: $2"; else echo "== FAIL: $2"; fails=$((fails+1)); fi; }

# ---- 1) bats 回归（启动前置自检的 16 条用例）----
# shellcheck disable=SC2034  # ELAPSED_MS 由 test_helper.bash 设置、在 bats 用例里使用
step "bats: toolchain/tests/startup-precheck-test.bats"
BATS_BIN="${BATS:-bats}"
if ! command -v "$BATS_BIN" >/dev/null 2>&1 && [ ! -x "$BATS_BIN" ]; then
  echo "!! 找不到 bats-core（$BATS_BIN）"
  echo "   安装：apt-get install -y bats   或   git clone --depth 1 https://github.com/bats-core/bats-core"
  record 1 "bats-core 不可用"
else
  "$BATS_BIN" "$HERE/startup-precheck-test.bats"
  record $? "bats 回归"
fi

# ---- 2) 静态断言（入口指向 wrapper / 清单含资产 / 不覆盖入口 / LABEL 与前提清单一致）----
step "静态断言: toolchain/tests/startup-contract-static-test.sh"
bash "$HERE/startup-contract-static-test.sh"
record $? "静态断言"

# ---- 3) 实跑验收（可选）----
if [ "$WITH_E2E" = 1 ]; then
  step "实跑验收: toolchain/tests/startup-e2e-test.sh"
  bash "$HERE/startup-e2e-test.sh"
  record $? "实跑验收"
else
  echo
  echo "（跳过实跑验收：加 --with-e2e 才会跑；需要 docker 与可写的 /sys/fs/cgroup）"
fi

echo
echo "=============================================================="
if [ "$fails" = 0 ]; then
  echo "== 全部通过 ✓"
  exit 0
fi
echo "== 有 $fails 项失败 ✗"
exit 1
