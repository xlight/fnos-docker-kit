# fnOS Docker 镜像的宿主前提清单（**单一来源**）
#
# 消费方（改动这里要同步改这些地方，CI/回归会挡住不一致）：
#   1. wrapper：`toolchain/assets/fnos-docker-entry` —— 输出"缺什么/怎么补"时用本表文案
#   2. 公开文档：`toolchain/README.public.md`、`toolchain/docs/public-usage.md`
#   3. 公开 CI：`toolchain/ci-public/public-ci.yml` —— 镜像 LABEL 与本表逐条比对
#   4. 回归：`toolchain/tests/startup-contract-static-test.sh`（本表文案 ⊆ wrapper 输出文案）
#
# 层级：**硬性** = 缺了必然起不来（systemd 初始化阶段就死）→ wrapper 以 EX_CONFIG(78) 退出；
#       **软性** = 缺了能起但功能受限 → wrapper 警告后继续。
# "怎么补"一列的文案 MUST 是 wrapper 输出的**逐字子串**（回归会核对 ✓）。

| id | 层级 | 判定方式 | 怎么补 | 镜像 LABEL |
| --- | --- | --- | --- | --- |
| cgroup_writable | 硬性 | 在 /sys/fs/cgroup 下试建探测子目录并立即删除 | 加 -v /sys/fs/cgroup:/sys/fs/cgroup:rw --cgroupns=host | org.fnos.docker.requires.cgroup=writable |
| cap_sys_admin | 硬性 | 读 /proc/self/status 的 CapEff 位（bit 21 = 0x200000） | 加 --cap-add SYS_ADMIN 或 --privileged | org.fnos.docker.requires.capabilities=SYS_ADMIN |
| inotify_instance | 硬性 | 试创建一个 inotify 实例（用完即关，不留痕） | 宿主调大 fs.inotify.max_user_instances | org.fnos.docker.requires.inotify=instance |
| device_passthrough | 软性 | 容器内存在块设备节点（/dev/nvme*、/dev/sd* 等） | 用 --device 透传专属盘 | org.fnos.docker.requires.devices=block-passthrough |
| sysblock_mask | 软性 | /sys/block 是独立挂载点（掩码 bind） | bind 掩码目录到 /sys/block | org.fnos.docker.requires.sysblock=masked |
| data_volumes | 软性 | pgdata / logs / www 三个挂载点都在 /proc/mounts 里 | pgdata/logs/www 各挂一个卷 | org.fnos.docker.requires.volumes=pgdata,logs,www |

说明：
#   * `/run` 不单列 —— 两条路径下它都不是 tmpfs（compose 只挂 /tmp、部署脚本只挂 /tmp），
#     而有 SYS_ADMIN 时 systemd 会自行挂载它 → 单列只会每次启动都打一条无意义警告。
#   * inotify 额度是**按 UID** 计的（宿主 root 与容器内 root 同一 UID）→ 容器内试建即可代表宿主现状。
#   * 专属存储（ZFS/PVE 的 zvol/nvme）属**可选**能力，不在硬性项里（否则"只起 fnOS 本体"这条
#     完全合法的用法也会被堵死）。
