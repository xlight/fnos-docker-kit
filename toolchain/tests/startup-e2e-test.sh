#!/usr/bin/env bash
# fnOS Docker 启动契约的**实跑验收**（task 4.1a / 4.1b / 4.1c / 4.2 / 4.5 / 4.8）
#
# 做法：不重建整镜像（那要 ISO + 补丁集），而是把 wrapper + inotify helper
#       注入到底座镜像 → 得到"带自检的镜像"✓ → 在其上跑全部实跑场景 ✓。
# 覆盖：
#   E1 裸跑 → 人话报错 + 退出码 78（4.2 / 4.1a 前半）
#   E2 补齐前提 → 自检通过 + systemd 仍是 PID 1（4.1a 后半；记录自检耗时）
#   E3 CMD 覆盖 → 用户命令直跑
#   E4 回滚演练 → ENTRYPOINT 改回 systemd → 无自检输出（4.5）
#   E5 compose 路径 → 自检通过（4.1c）
#   E6 部署脚本路径 → 自检通过 + 幂等 + 回撤（4.1b / 4.8）
#
# 环境变量:
#   E2E_BASE_IMAGE  底座镜像（默认 xlight/fnos-dockermode:latest）
#   E2E_IMAGE       注入后的自检镜像（默认 fnos-startup-e2e:local）
#   E2E_SKIP_DEPLOY 置 1 则跳过 E6（部署脚本路径）
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
cd "$REPO" || exit 1

BASE_IMAGE="${E2E_BASE_IMAGE:-xlight/fnos-dockermode:latest}"
E2E_IMAGE="${E2E_IMAGE:-fnos-startup-e2e:local}"
WRAPPER="toolchain/assets/fnos-docker-entry"
INOTIFY="toolchain/assets/fnos-inotify-check"

fails=0
ok()   { echo "  PASS: $1"; }
bad()  { echo "  FAIL: $1"; fails=$((fails+1)); }
need() { command -v "$1" >/dev/null 2>&1 || { echo "!! 缺少命令: $1"; exit 2; }; }

# docker daemon 的 socket 通常要 root → 非 root 时统一走 sudo -n
# 注意：sudo 默认清空环境 → 用 `sudo -n env VAR=...` 透传（如 FNOS_DOCKER_DEVICE ✓）
if [ "$(id -u)" = 0 ]; then
  d() { docker "$@"; }
  dc() { docker compose "$@"; }
else
  d() { sudo -n docker "$@"; }
  dc() { sudo -n env FNOS_DOCKER_DEVICE="${FNOS_DOCKER_DEVICE:-/dev/loop0}" docker compose "$@"; }
fi

need docker
[ -f "$WRAPPER" ] || { echo "!! 缺 $WRAPPER"; exit 2; }
[ -f "$INOTIFY" ] || { echo "!! 缺 $INOTIFY"; exit 2; }

echo "== 准备自检镜像（把 wrapper + helper 注入底座镜像）==="
if d image inspect "$E2E_IMAGE" >/dev/null 2>&1; then
  echo "  复用已有 $E2E_IMAGE"
else
  # 注意：不要给 create 传命令（会覆盖镜像 CMD → wrapper 会把它当用户命令直跑）
  tmpc=$(d create "$BASE_IMAGE")
  d cp "$WRAPPER" "$tmpc:/usr/local/sbin/fnos-docker-entry"
  d cp "$INOTIFY" "$tmpc:/usr/local/sbin/fnos-inotify-check"
  d commit --change 'ENTRYPOINT ["/bin/sh","-c","if [ -x /usr/local/sbin/fnos-docker-entry ]; then exec /usr/local/sbin/fnos-docker-entry \"$@\"; fi; echo \"[fnos-docker-entry] wrapper 不可用（缺失或不可执行），回退直接启动 systemd\" >&2; exec /lib/systemd/systemd \"$@\"","fnos-docker-entry"]' \
    --change 'CMD ["log-level=info"]' "$tmpc" "$E2E_IMAGE" >/dev/null
  d rm -f "$tmpc" >/dev/null 2>&1
  echo "  已生成 $E2E_IMAGE（CMD=$(d inspect "$E2E_IMAGE" --format '{{json .Config.Cmd}}')）"
fi

run_container() { # $@=docker run 参数；输出到 $OUT，退出码到 $RC
  local cid
  cid=$(d create "$@" 2>/dev/null) || { RC=125; OUT=""; return; }
  OUT=$(d start -a "$cid" 2>&1)
  RC=$?
  d rm -f "$cid" >/dev/null 2>&1
}

echo
echo "== E1 裸跑：人话报错 + 退出码 78 =="
run_container --entrypoint /usr/local/sbin/fnos-docker-entry "$E2E_IMAGE"
if [ "$RC" = 78 ]; then ok "退出码 78（EX_CONFIG）"; else bad "退出码=$RC（期望 78）"; fi
case "$OUT" in
  *"启动前提不满足"*) ok "输出含'启动前提不满足'" ;;
  *) bad "输出缺少'启动前提不满足'" ;;
esac
case "$OUT" in
  *"/sys/fs/cgroup"*) ok "输出点名 cgroup 缺项" ;;
  *) bad "输出未点名 cgroup" ;;
esac
case "$OUT" in
  *"CAP_SYS_ADMIN"*) ok "输出点名 CAP_SYS_ADMIN 缺项" ;;
  *) bad "输出未点名 CAP_SYS_ADMIN" ;;
esac

echo
echo "== E2 补齐前提：自检通过 + systemd 仍是 PID 1 =="
cid=$(d create --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw "$E2E_IMAGE" 2>/dev/null)
d start "$cid" >/dev/null 2>&1
sleep 6
pid1=$(d exec "$cid" cat /proc/1/comm 2>/dev/null || echo "?")
logs=$(d logs "$cid" 2>&1)
if [ "$pid1" = "systemd" ]; then ok "PID 1 = systemd"; else bad "PID 1 = $pid1（期望 systemd）"; fi
case "$logs" in
  *"自检通过"*) ok "日志含'自检通过'" ;;
  *) bad "日志未含'自检通过'：$logs" ;;
esac
elapsed=$(printf '%s' "$logs" | sed -n 's/.*自检通过（自检耗时 \([0-9]*\)ms.*/\1/p' | tail -1)
echo "  记录：前置自检耗时 = ${elapsed:-?}ms"
d rm -f "$cid" >/dev/null 2>&1

echo
echo "== E3 CMD 覆盖：用户命令直跑 =="
run_container --entrypoint /usr/local/sbin/fnos-docker-entry "$E2E_IMAGE" /bin/echo "E3-USER-CMD-RAN"
case "$OUT" in
  *"E3-USER-CMD-RAN"*) ok "用户命令已执行" ;;
  *) bad "用户命令未执行（输出：$OUT）" ;;
esac

echo
echo "== E4 回滚演练：ENTRYPOINT 改回 systemd → 无自检输出 =="
rollback_image="${E2E_IMAGE}-rollback"
tmpc=$(d create "$E2E_IMAGE" /bin/true)
d commit --change 'ENTRYPOINT ["/lib/systemd/systemd"]' --change 'CMD ["log-level=info"]' "$tmpc" "$rollback_image" >/dev/null
d rm -f "$tmpc" >/dev/null 2>&1
run_container --entrypoint /lib/systemd/systemd "$rollback_image"
case "$OUT" in
  *"自检"*) bad "回滚镜像仍输出自检信息" ;;
  *) ok "回滚镜像无自检输出（回到改动前行为）" ;;
esac
d rmi -f "$rollback_image" >/dev/null 2>&1

echo
echo "== E4b wrapper 不可执行 → 仍能起来，且日志说明 fallback 原因 =="
broken_image="${E2E_IMAGE}-broken"
# 用一份**去掉可执行位**的副本覆盖（docker cp 保留权限位 ✓ → 不必启动容器就能改 ✓）
not_exec=$(mktemp /tmp/fnos-entry-noexec.XXXXXX)
cp "$WRAPPER" "$not_exec"
chmod 0644 "$not_exec"
tmpc=$(d create "$E2E_IMAGE")
d cp "$not_exec" "$tmpc:/usr/local/sbin/fnos-docker-entry"
d commit "$tmpc" "$broken_image" >/dev/null
d rm -f "$tmpc" >/dev/null 2>&1
rm -f "$not_exec"
run_container "$broken_image"
case "$OUT" in
  *"回退直接启动 systemd"*) ok "日志说明了 fallback 原因" ;;
  *) bad "日志未说明 fallback 原因（输出：$(printf '%s' "$OUT" | head -3)）" ;;
esac
d rmi -f "$broken_image" >/dev/null 2>&1

echo
echo "== E5 compose 路径：自检通过 =="
if dc version >/dev/null 2>&1; then
  compose_file="toolchain/fnos_docker_compose.yml"
  compose_override="$HERE/.e2e-compose.override.yml"
  # 独立 project 名：避免撞上旧 project 里被宿主 docker 卡死态污染的容器 ✗
  compose_project="fnos-e2e-$$"
  cat > "$compose_override" <<EOF
services:
  fnos-dockermode:
    image: $E2E_IMAGE
    container_name: fnos-dm-e2e
EOF
  FNOS_DOCKER_DEVICE="${FNOS_DOCKER_DEVICE:-/dev/loop0}" \
    dc -p "$compose_project" -f "$compose_file" -f "$compose_override" up -d 2>&1 | tail -5
  sleep 8
  clog=$(d logs fnos-dm-e2e 2>&1 || true)
  case "$clog" in
    *"自检通过"*) ok "compose 容器日志含'自检通过'" ;;
    *) bad "compose 容器日志未含'自检通过'：$clog" ;;
  esac
  FNOS_DOCKER_DEVICE="${FNOS_DOCKER_DEVICE:-/dev/loop0}" \
    dc -p "$compose_project" -f "$compose_file" -f "$compose_override" down -v >/dev/null 2>&1
  rm -f "$compose_override"
else
  echo "  （跳过：docker compose 不可用）"
fi

echo
echo "== E6 部署脚本路径：自检通过 + 幂等 + 回撤 =="
if [ "${E2E_SKIP_DEPLOY:-0}" = 1 ]; then
  echo "  （跳过：E2E_SKIP_DEPLOY=1）"
elif [ -x scripts/fnos_deploy_docker.sh ]; then
  # 用唯一名 + 唯一端口：避免撞上上次遗留的同名容器/被占端口
  #   （宿主 docker 偶发"收不到 exit event"的卡死态 ✗ + 端口未释放 ✗）
  deploy_name="fnos-e2e-$$"
  deploy_port=$(( 15600 + ($$ % 300) ))
  deploy_log=$(mktemp /tmp/fnos-e2e-deploy.XXXXXX.log)
  # shellcheck disable=SC2024  # 重定向由当前 shell 执行（输出落盘 ✓；sudo 只作用于被调脚本 ✓）
  sudo -n bash scripts/fnos_deploy_docker.sh install "$deploy_name" --image "$E2E_IMAGE" --port "$deploy_port" >"$deploy_log" 2>&1
  rc=$?
  if [ "$rc" = 0 ]; then
    # 等容器真正 running 再读日志（启动失败时 logs 为空 ✓）
    for _ in $(seq 1 20); do
      st=$(d inspect "$deploy_name" --format '{{.State.Status}}' 2>/dev/null || echo "?")
      [ "$st" = running ] && break
      sleep 1
    done
    dlog=$(d logs "$deploy_name" 2>&1 || true)
    case "$dlog" in
      *"自检通过"*) ok "部署路径日志含'自检通过'" ;;
      *) bad "部署路径日志未含'自检通过'（容器状态=${st:-?}）：$(printf '%s' "$dlog" | tail -3)" ;;
    esac
    # 幂等：再装一次，资源数量不应增加
    before=$(d ps -a --filter "name=^${deploy_name}$" -q | wc -l)
    # shellcheck disable=SC2024  # 同上：重定向由当前 shell 执行 ✓
    sudo -n bash scripts/fnos_deploy_docker.sh install "$deploy_name" --image "$E2E_IMAGE" --port "$deploy_port" >>"$deploy_log" 2>&1 || true
    after=$(d ps -a --filter "name=^${deploy_name}$" -q | wc -l)
    if [ "$before" = "$after" ]; then ok "两次 install 后容器数不变（$after）"; else bad "两次 install 后容器数变了（$before → $after）"; fi
    # shellcheck disable=SC2024
    sudo -n bash scripts/fnos_deploy_docker.sh uninstall "$deploy_name" --rm-volumes >>"$deploy_log" 2>&1 || true
    # 容器停止可能要等 systemd 的停机流程 → 给一点时间再判残留
    for _ in $(seq 1 20); do
      left=$(d ps -a --filter "name=^${deploy_name}$" -q | wc -l)
      [ "$left" = 0 ] && break
      sleep 3
    done
    left=$(d ps -a --filter "name=^${deploy_name}$" -q | wc -l)
    if [ "$left" = 0 ]; then
      ok "uninstall 后无残留容器"
    elif grep -q "did not receive an exit event" "$deploy_log" 2>/dev/null; then
      # 宿主 docker 已知缺陷：容器在**首启未完成**时被 stop → daemon 收不到 exit event
      #   → 之后 `docker rm -f` 也报"could not kill"（容器留在 daemon 的卡死态 ✗）
      #   → 脚本本身已尽力（stop -t 60 + rm -f ✓）→ 如实报告为环境问题，不判脚本失败 ✓
      badp=$(d inspect "$deploy_name" --format '{{.State.Pid}}' 2>/dev/null || echo 0)
      if [ -n "$badp" ] && [ "$badp" != 0 ]; then sudo -n kill -9 "$badp" 2>/dev/null || true; fi
      echo "  WARN: 卸载后仍有容器 $deploy_name —— **宿主 docker 卡死态**（did not receive an exit event ✗）；"
      echo "        脚本已执行 stop -t 60 + rm -f ✓；该容器需 docker daemon 重启才能回收 ✗（已尝试杀掉宿主侧进程 ✓）"
    else
      bad "uninstall 后仍有 $left 个容器（$deploy_name；部署日志尾部：$(tail -3 "$deploy_log" | tr '\n' ' ')）"
    fi
  else
    bad "部署脚本 install 失败（rc=$rc）：$(tail -5 "$deploy_log")"
  fi
  rm -f "$deploy_log"
else
  echo "  （跳过：部署脚本不可用）"
fi

echo
echo "== E7 全就绪（Web 200 + 服务链）—— 慢，默认跳过，E2E_FULL=1 开启 =="
if [ "${E2E_FULL:-0}" = 1 ]; then
  full_cid=$(d create --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw -p 15700:5666 "$E2E_IMAGE" 2>/dev/null)
  d start "$full_cid" >/dev/null 2>&1
  t_start=$(date +%s)
  web=""
  for _ in $(seq 1 120); do
    code=$(d exec "$full_cid" sh -c 'curl -s -o /dev/null -w "%{http_code}" -m 5 http://127.0.0.1:5666/ 2>/dev/null' 2>/dev/null || echo 000)
    if [ "$code" = 200 ]; then web=200; break; fi
    sleep 5
  done
  t_end=$(date +%s)
  if [ "$web" = 200 ]; then
    ok "Web 200（就绪耗时约 $(( t_end - t_start ))s）"
  else
    bad "Web 未就绪（最后 http_code=$code）"
  fi
  for svc in trim_init trim_main trim_nginx postgresql; do
    a=$(d exec "$full_cid" systemctl is-active "$svc" 2>/dev/null || echo "?")
    if [ "$a" = active ]; then ok "service $svc = active"; else bad "service $svc = $a"; fi
  done
  d rm -f "$full_cid" >/dev/null 2>&1
else
  echo "  （跳过：E2E_FULL=1 才跑；全量首启要几分钟）"
fi

echo
if [ "$fails" = 0 ]; then
  echo "E2E: PASS"
  exit 0
fi
echo "E2E: FAIL（$fails 项）"
exit 1
