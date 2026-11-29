# fnOS 容器化公开工具链

从飞牛 fnOS **官方 ISO** 构建容器镜像的最小公开集（补丁施加器、版本化补丁集、
成像工具、编排器、部署脚本、自测），配合你自己的官方 ISO 使用。

本仓把发布拆成四个单元：**观察**（每天探测新版，只开一条可见的状态 Issue）、
**搬运**（私有真源每次提交都自动同步到本仓）、**发布**（分级触发：新版本首发由机器取证
自动发布，同版本修正需人工证据）、**构建**（显式声明才出镜像）。

```bash
# 1) 看有没有新版（观察单元每天自动跑；这里可手动触发）
gh workflow run public-watch.yml

# 2) 有新版 → 人工 rebase 出补丁集 → 提交回真源（搬运单元自动同步，发布单元自动取证发布）
#    首发：机器在出厂件上逐站验哈希 → 通过即发 v<ver>
#    修正：还要人工产出的「意图 + 行为验收」两份证据（绑定补丁集 sha256）
sudo bash toolchain/rehearse-build.sh --version 1.2.1000        # 可选：本地预演
bash toolchain/publish.sh --patchset 1.2.1000 --image 1.2.1000 # 需要镜像时显式构建
```

每一次发布都带**可公开核验的证据**（校验环境来源、逐站命中数、出厂指纹），随 Release 资产发布。

## 怎么跑起来（Docker）

本仓发布的是 **fnOS 整机镜像**（systemd 作 PID 1 的完整操作系统 ✓，不是普通应用容器 ✓）。
fnOS 对宿主有**硬性前提**，缺了会在初始化阶段**静默**退出（exit 255、容器秒退、`docker logs` 全空）。
新构建的镜像自带**启动前置自检**（入口 wrapper ✓）→ 缺前提时逐条点名"缺什么/怎么补"，
并以 `EX_CONFIG(78)` 退出 ✓。

> 最短可跑命令（无专属存储的"整机"用法 ✓）：
>
> ```bash
> docker run -d --name fnos \
>   --privileged --cgroupns=host \
>   -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
>   -p 5666:5666 \
>   xlight/fnos-dockermode:latest
> ```
>
> 起来后 Web UI 在 `http://<宿主>:5666/` ✓。

### 宿主前提（缺硬性项 → 自检直接点名并退出 78）

| 前提 | 层级 | 判定方式 | 怎么补 |
| --- | --- | --- | --- |
| cgroup 树可写 | 硬性 | 在 `/sys/fs/cgroup` 下试建探测子目录并立即删除 | 加 `-v /sys/fs/cgroup:/sys/fs/cgroup:rw --cgroupns=host` |
| `CAP_SYS_ADMIN` | 硬性 | 读 `/proc/self/status` 的 `CapEff` 位（bit 21） | 加 `--cap-add SYS_ADMIN` 或 `--privileged` |
| 可创建 inotify 实例 | 硬性 | 试创建一个 inotify 实例（用完即关） | 宿主调大 `fs.inotify.max_user_instances` |
| 设备透传 | 软性 | 容器内存在块设备节点 | 用 `--device` 透传专属盘 |
| `/sys/block` 掩码 | 软性 | `/sys/block` 是独立挂载点 | bind 掩码目录到 `/sys/block` |
| pgdata/logs/www 卷 | 软性 | 三个挂载点都在 `/proc/mounts` 里 | pgdata/logs/www 各挂一个卷 |

单一来源：[toolchain/docs/fnos-docker-prereqs.md](toolchain/docs/fnos-docker-prereqs.md) ✓
（镜像 LABEL `org.fnos.docker.requires.*` 与它一致 ✓，CI 会比对 ✓）。

### 为什么裸跑会静默失败

fnOS 启动要 systemd 建自己的 cgroup 层级、要 `CAP_SYS_ADMIN` 挂载/建节点、还要 inotify 实例
（宿主额度耗尽时同样 exit 255 ✓）。这三件事缺任一，systemd 都在**还没接管日志之前**退出 →
容器看起来"秒退、零输出" ✓。自检 wrapper 把它们提前到最前面，逐条点名 ✓。

### 失败诊断三步

1. `docker logs <容器>` —— 新镜像会直接打印缺哪项、怎么补 ✓；
2. 容器内 `/var/log/fnos-startup-precheck.log` —— 同样的内容落盘 ✓（容器被删也还在 ✓，前提是 `/var/log` 是卷 ✓）；
3. `docker inspect <镜像> --format '{{json .Config.Labels}}'` —— 看镜像声明的宿主前提 ✓。

### 三条边界（必读）

1. **自检只在含 wrapper 的新构建镜像里生效** ✓ —— 已发布的旧 tag 裸跑仍会静默 ✓
   （Hub 的 tag 去重不会重建旧 tag ✓）。要诊断就用**新构建**的镜像 ✓。
2. **想留失败证据就别加 `--rm`** ✓ —— `--rm` 会连容器带 stdout 一起删 ✓；
   或者去容器内 `/var/log/fnos-startup-precheck.log` 看 ✓。
3. **镜像没有 `HEALTHCHECK`** ✓ —— `docker import` 的 `--change` 不支持该指令 ✓；
   就绪与否看 Web 是否 200 ✓，`docker ps` 显示 `Up` **不代表就绪** ✓。

### 实测参考（2026-11，宿主 Docker 26.1.5）

| 项 | 实测 |
|---|---|
| 裸跑 | exit **78** ✓ + 逐条点名缺项 ✓ |
| 补齐前提后的自检耗时 | **50–130ms** ✓（预算是 <1s ✓） |
| 容器起来 → Web 200（带三个卷 ✓） | **57–74 秒** ✓ |
| 不带卷（overlay copy-up ✓） | 慢一个量级 ✓（高负载下实测 31min 未就绪 ✓） |

宿主 Docker 环境的已知坑（`docker run` reap 卡顿 ✓ / 容器 `/tmp` noexec ✓ / sudo 清环境 ✓ /
daemon 的 `exit event` 卡死态 ✓ 等）见
[toolchain/docs/public-usage.md](toolchain/docs/public-usage.md) §3d ✓。

完整用法见 [toolchain/docs/public-usage.md](toolchain/docs/public-usage.md)（安装/构建/部署/边界/免责声明/协作规则）。
