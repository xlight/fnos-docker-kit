#!/usr/bin/env bats
# fnOS Docker 启动前置自检（wrapper）回归用例
#
# 覆盖（design D1–D10 / tasks 1.1–1.3）：
#   1  硬性缺失报错（cgroup 不可写 → 点名 + 退出码 78）
#   2  硬性缺失报错（CAP_SYS_ADMIN 缺失 → 点名）
#   3  inotify 额度耗尽 → 点名
#   4  软性缺失只警告、继续启动
#   5  跳过开关留下痕迹
#   6  wrapper 不可用时的 fallback（入口层）+ 前提齐备时把控制权交给 systemd
#   7  CMD 覆盖：用户命令直跑、不做前提自检
#   8  输出双通道：stdout + 容器内持久日志
#   9  退出码可区分（78 = 前提未满足）
#   10 耗时预算 <1s
#   11 日志落点不被符号链接劫持
#   12 探测无残留（cgroup 树干净）
#   13 诊断落盘失败不阻止启动
#   14 输出不含宿主设备清单
#
# 用例不碰真环境：探测来源全部指向假根（FNOS_DOCKER_FAKE_ROOT）✓ → 不需 privileged ✓
#
# shellcheck disable=SC2030,SC2031  # OUTPUT/STATUS 由 helper 在子 shell 里赋值 → 用例里读取（有意为之 ✓）

load test_helper

setup() {
  setup_fake_root
  PRECHECK_LOG="$BATS_TEST_TMPDIR/precheck.log"
  STUB_SYSTEMD_LOG="$BATS_TEST_TMPDIR/systemd.log"
  rm -f "$PRECHECK_LOG" "$STUB_SYSTEMD_LOG"
}

@test "硬性前提缺失：cgroup 不可写 → 点名缺项并以 78 退出" {
  break_cgroup
  run_wrapper

  [ "$STATUS" -eq 78 ]
  [[ "$OUTPUT" == *"启动前提不满足"* ]]
  [[ "$OUTPUT" == *"/sys/fs/cgroup"* ]]
  [[ "$OUTPUT" == *"--cgroupns=host"* ]]
  [[ "$OUTPUT" == *"退出码 78"* ]]
}

@test "硬性前提缺失：CAP_SYS_ADMIN 缺失 → 点名缺项并以 78 退出" {
  drop_cap_sys_admin
  run_wrapper

  [ "$STATUS" -eq 78 ]
  [[ "$OUTPUT" == *"缺 CAP_SYS_ADMIN"* ]]
  [[ "$OUTPUT" == *"--cap-add SYS_ADMIN"* ]]
}

@test "硬性前提缺失：inotify 额度耗尽 → 点名该项" {
  STUB_INOTIFY_RC=28 run_wrapper

  [ "$STATUS" -eq 78 ]
  [[ "$OUTPUT" == *"inotify"* ]]
  [[ "$OUTPUT" == *"max_user_instances"* ]]
}

@test "判定手段自身失败（探测返回未知码）→ 按未通过处理，不当通过" {
  STUB_INOTIFY_RC=2 run_wrapper

  [ "$STATUS" -eq 78 ]
  [[ "$OUTPUT" == *"无法判定 inotify"* ]]
}

@test "软性前提缺失：只警告不阻断，fnOS 照常启动" {
  strip_soft_mounts
  run_wrapper

  [ "$STATUS" -eq 0 ]
  [[ "$OUTPUT" == *"软性前提未满足"* ]]
  [[ "$OUTPUT" == *"没有透传任何块设备"* ]]
  [[ "$OUTPUT" == *"/sys/block 未做掩码挂载"* ]]
  [[ "$OUTPUT" == *"未挂独立卷"* ]]
  [[ "$OUTPUT" == *"自检通过"* ]]
  # 前提齐备路径也照样把控制权交给 systemd
  [ -s "$STUB_SYSTEMD_LOG" ]
}

@test "逃生开关：跳过自检并留下痕迹" {
  set +e
  OUTPUT=$(
    FNOS_DOCKER_FAKE_ROOT="$FAKE_ROOT" \
    FNOS_DOCKER_SYSTEMD="$SHIMS/fake-systemd" \
    FNOS_DOCKER_INOTIFY_CHECK="$SHIMS/fake-inotify-check" \
    FNOS_DOCKER_PRECHECK_LOG="$PRECHECK_LOG" \
    STUB_SYSTEMD_LOG="$STUB_SYSTEMD_LOG" \
    FNOS_DOCKER_SKIP_PRECHECK=1 \
    "$WRAPPER" 2>&1
  )
  STATUS=$?
  set -e

  [ "$STATUS" -eq 0 ]
  [[ "$OUTPUT" == *"自检已跳过"* ]]
  grep -q "自检已跳过" "$PRECHECK_LOG"
}

@test "前提齐备：自检通过并 exec systemd" {
  run_wrapper

  [ "$STATUS" -eq 0 ]
  [[ "$OUTPUT" == *"自检通过"* ]]
  [ -s "$STUB_SYSTEMD_LOG" ]
}

@test "CMD 覆盖：用户命令直跑，不做前提自检也不报误导性错误" {
  break_cgroup
  set +e
  OUTPUT=$(
    FNOS_DOCKER_FAKE_ROOT="$FAKE_ROOT" \
    FNOS_DOCKER_SYSTEMD="$SHIMS/fake-systemd" \
    FNOS_DOCKER_INOTIFY_CHECK="$SHIMS/fake-inotify-check" \
    FNOS_DOCKER_PRECHECK_LOG="$PRECHECK_LOG" \
    STUB_SYSTEMD_LOG="$STUB_SYSTEMD_LOG" \
    "$WRAPPER" /bin/echo "用户命令已执行" 2>&1
  )
  STATUS=$?
  set -e

  [ "$STATUS" -eq 0 ]
  [[ "$OUTPUT" == *"用户命令已执行"* ]]
  [[ "$OUTPUT" != *"启动前提不满足"* ]]
  [ ! -f "$PRECHECK_LOG" ]
}

@test "输出双通道：stdout 与容器内持久日志都有诊断" {
  break_cgroup
  run_wrapper

  [ "$STATUS" -eq 78 ]
  [[ "$OUTPUT" == *"/sys/fs/cgroup"* ]]
  [ -f "$PRECHECK_LOG" ]
  grep -q "/sys/fs/cgroup" "$PRECHECK_LOG"
}

@test "退出码可区分：前提未满足 = 78，其它失败 = 1" {
  break_cgroup
  run_wrapper
  [ "$STATUS" -eq 78 ]

  set +e
  OUTPUT=$(
    FNOS_DOCKER_FAKE_ROOT="$FAKE_ROOT" \
    FNOS_DOCKER_SYSTEMD="$FAKE_ROOT/does-not-exist" \
    FNOS_DOCKER_INOTIFY_CHECK="$SHIMS/fake-inotify-check" \
    FNOS_DOCKER_PRECHECK_LOG="$PRECHECK_LOG" \
    "$WRAPPER" 2>&1
  )
  STATUS=$?
  set -e
  [ "$STATUS" -eq 1 ]
}

@test "耗时预算：自检自身 <1s" {
  run_wrapper_timed
  [ "$STATUS" -eq 0 ]
  [ "$ELAPSED_MS" -lt 1000 ]
}

@test "时间基准：/proc/uptime 小数部分是 08 这类前导零时不炸（曾按八进制解析而崩）" {
  # 回归：shell 算术默认把 "08" 当八进制 → "Illegal number: 08" → wrapper 崩 → 回退 systemd
  printf '12345.08 12345.08\n' > "$FAKE_ROOT/proc/uptime"
  run_wrapper

  [ "$STATUS" -eq 0 ]
  [[ "$OUTPUT" != *"Illegal number"* ]]
  [[ "$OUTPUT" == *"自检通过"* ]]
}

@test "安全写入：日志落点是符号链接时不跟随（不被劫持）" {
  local target="$BATS_TEST_TMPDIR/hijacked"
  rm -f "$target" "$PRECHECK_LOG"
  ln -s "$target" "$PRECHECK_LOG"

  break_cgroup
  run_wrapper

  [ "$STATUS" -eq 78 ]
  [ ! -e "$target" ]
  [[ "$OUTPUT" == *"符号链接"* ]]
}

@test "探测不留痕：cgroup 树里没有残留探测目录" {
  run_wrapper
  [ "$STATUS" -eq 0 ]
  [ -z "$(ls -A "$FAKE_ROOT/sys/fs/cgroup" 2>/dev/null)" ]
}

@test "诊断落盘失败不阻止启动（只保证 stdout）" {
  PRECHECK_LOG="/proc/不存在的目录/precheck.log"
  break_cgroup
  run_wrapper

  # 前提缺失 → 仍以 78 退出，且没有因为落盘失败而崩在别处
  [ "$STATUS" -eq 78 ]
  [[ "$OUTPUT" == *"/sys/fs/cgroup"* ]]
}

@test "输出边界：不打印宿主设备清单/序列号" {
  strip_soft_mounts
  run_wrapper

  [ "$STATUS" -eq 0 ]
  [[ "$OUTPUT" != *"/dev/nvme"* ]]
  [[ "$OUTPUT" != *"/dev/sd"* ]]
  [[ "$OUTPUT" != *"serial"* ]]
  [[ "$OUTPUT" != *"序列号"* ]]
}
