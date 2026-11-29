#!/usr/bin/env bash
# bats 公共 helper —— 构造"假根"（fake root），让 wrapper 的探测来源完全确定
#
# wrapper 的四个探测来源：/proc/self/status、/proc/mounts、/sys/fs/cgroup、/dev
# → 通过 FNOS_DOCKER_FAKE_ROOT 全部指向假根 ✓ → 用例不碰真环境 ✓（不需 privileged ✓）
#
# 另有三个路径钩子：
#   FNOS_DOCKER_SYSTEMD        → 假 systemd（记录被调用）
#   FNOS_DOCKER_INOTIFY_CHECK  → 假 inotify 探测 helper（按 $STUB_INOTIFY_RC 返回）
#   FNOS_DOCKER_PRECHECK_LOG   → 日志落点
#
# shellcheck disable=SC2034  # OUTPUT/STATUS/ELAPSED_MS 是给 bats 用例消费的导出量

WRAPPER="${WRAPPER:-$BATS_TEST_DIRNAME/../assets/fnos-docker-entry}"
SHIMS="${SHIMS:-$BATS_TEST_DIRNAME/shims}"

# 临时目录兜底：部分发行版的 bats（如 Ubuntu 22.04 的包）不设置 BATS_TEST_TMPDIR，
# 直接用会得到 "/precheck.log" 这种根路径 → 非 root 必失败。统一走可写兜底。
BATS_TMP="${BATS_TEST_TMPDIR:-${TMPDIR:-/tmp}}/fnos-bats-$$"
mkdir -p "$BATS_TMP" 2>/dev/null || true

# 造一个"前提齐备"的假根：cgroup 可写、CapEff 带 CAP_SYS_ADMIN、三卷都已挂载
setup_fake_root() {
  FAKE_ROOT="$BATS_TMP/fnos-fakeroot"
  rm -rf "$FAKE_ROOT"
  mkdir -p "$FAKE_ROOT/proc/self" "$FAKE_ROOT/sys/fs/cgroup" "$FAKE_ROOT/sys/block" "$FAKE_ROOT/dev"

  cat > "$FAKE_ROOT/proc/self/status" <<'EOF'
Name:	fnos-docker-entry
Umask:	0022
State:	S (sleeping)
CapInh:	0000000000000000
CapPrm:	000001ffffffffff
CapEff:	000001ffffffffff
CapBnd:	000001ffffffffff
EOF

  cat > "$FAKE_ROOT/proc/mounts" <<'EOF'
overlay / overlay rw,relatime 0 0
tmpfs /run tmpfs rw,nosuid,nodev 0 0
/dev/sda1 /var/log ext4 rw,relatime 0 0
/dev/sda2 /var/lib/postgresql/15/main ext4 rw,relatime 0 0
/dev/sda3 /usr/trim/www ext4 rw,relatime 0 0
EOF
}

# 让"cgroup 不可写"成为确定性事实：把 /sys/fs/cgroup 换成一个普通文件
break_cgroup() {
  rm -rf "$FAKE_ROOT/sys/fs/cgroup"
  : > "$FAKE_ROOT/sys/fs/cgroup"
}

# 让 CAP_SYS_ADMIN 缺失成为确定性事实
drop_cap_sys_admin() {
  sed -i 's/^CapEff:.*/CapEff:\t00000000a80425fb/' "$FAKE_ROOT/proc/self/status"
}

# 去掉卷与掩码挂载 → 触发软性警告
strip_soft_mounts() {
  cat > "$FAKE_ROOT/proc/mounts" <<'EOF'
overlay / overlay rw,relatime 0 0
EOF
}

# 跑 wrapper：把 stdout+stderr 收进 $OUTPUT，退出码进 $STATUS
run_wrapper() {
  set +e
  OUTPUT=$(
    FNOS_DOCKER_FAKE_ROOT="$FAKE_ROOT" \
    FNOS_DOCKER_SYSTEMD="$SHIMS/fake-systemd" \
    FNOS_DOCKER_INOTIFY_CHECK="$SHIMS/fake-inotify-check" \
    FNOS_DOCKER_PRECHECK_LOG="${PRECHECK_LOG:-$BATS_TMP/precheck.log}" \
    STUB_SYSTEMD_LOG="${STUB_SYSTEMD_LOG:-$BATS_TMP/systemd.log}" \
    STUB_INOTIFY_RC="${STUB_INOTIFY_RC:-0}" \
    "$WRAPPER" "$@" 2>&1
  )
  STATUS=$?
  set -e
}

# 跑 wrapper 并计时（毫秒）
run_wrapper_timed() {
  local t0 t1
  t0=$(date +%s%N)
  run_wrapper "$@"
  t1=$(date +%s%N)
  ELAPSED_MS=$(( (t1 - t0) / 1000000 ))
}
