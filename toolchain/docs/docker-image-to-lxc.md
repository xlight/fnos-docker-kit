# 从 Docker 镜像生成 PVE LXC 容器（无 ISO / 无公开 LXC 模板时）

GitHub Release **只发布文本资产**（补丁集、索引、取证证据、指纹），不发布镜像产物；
Docker Hub 上有 `xlight/fnos-dockermode:<tag>`。本文说明如何**从 Docker 镜像导出 rootfs，
变成 PVE LXC 容器**——不需要官方 ISO，也不需要本项目的私有构建流水线。

> 原理：Docker 镜像与本项目 LXC 镜像用的是**同一套 rootfs**（systemd 整机、AOB 补丁、
> 用户态垫片都已烘焙进镜像）。差别只在运行时的宿主参数：Docker 靠 `docker run`，
> LXC 靠 `pct` + `/etc/pve/lxc/<ctid>.conf`。

## 0. 前提与边界

- PVE 宿主（本文按 PVE 8/9 写），`pct` 可直接用（root）。
- 一台能跑 `docker` 的机器（可以是 PVE 宿主本身，也可以是别的机器，中间用 tar 传递）。
- 磁盘：**镜像 tar ≈ 7–9 GB**，容器 rootfs 建议 **≥16 GB**；`/var/lib/vz` 或目标存储池要留足空间。
- 安全边界：**只透传你自己专属的块设备**；绝不把宿主系统盘、别的 VM/CT 的盘、正在用的 `md*/trim_*` 透传进容器。
- LXC 容器是 **privileged**（`--unprivileged 0`）：fnOS 要 `CAP_SYS_ADMIN` 等能力；更安全的
  unprivileged 模式未经本项目验证，不保证能起来。

## 1. 导出 Docker 镜像的 rootfs

在能跑 docker 的机器上（下面用 PVE 宿主举例）：

```bash
IMAGE=xlight/fnos-dockermode:1.2.1102-ota   # 换成你要的版本 tag
TAR=/var/lib/vz/template/cache/fnos-1.2.1102-ota.tar.gz

docker pull "$IMAGE"
docker create --name fnos-lxc-src "$IMAGE"      # 只创建不启动：避免 fnOS 初始化
docker export fnos-lxc-src | gzip > "$TAR"       # 导出的是 plain rootfs tar（不含 layer/config）
docker rm fnos-lxc-src

ls -lh "$TAR"                                    # 约 2–3 GB（gzip 后）
```

> 如果 docker 在别的机器上：`scp` 这个 `tar.gz` 到 PVE 的 `/var/lib/vz/template/cache/`。
>
> `docker export` **丢弃了 ENTRYPOINT/CMD/LABEL**——这正是我们要的：LXC 不需要 Docker 的启动自检 wrapper，
> 它直接跑 systemd（PID 1）。镜像里的补丁和 `.so` 垫片仍在 rootfs 里 ✓。

## 2. 建 LXC 容器

```bash
CTID=202
STORAGE=local-lvm            # 换成你的 PVE 存储池
TAR=/var/lib/vz/template/cache/fnos-1.2.1102-ota.tar.gz

pct create "$CTID" "$TAR" \
  --hostname fnos-lxc-$CTID \
  --cores 4 --memory 8192 --swap 0 \
  --unprivileged 0 \
  --rootfs "${STORAGE}:16" \
  --features 'nesting=1,fuse=1,mknod=1,mount=nfs;cifs' \
  --net0 name=eth0,bridge=vmbr0,type=veth,ip=dhcp,ip6=manual \
  --ostype debian
```

参数为什么这么写：

| 参数 | 原因 |
| --- | --- |
| `--unprivileged 0` | fnOS 要挂载/建设备节点 → 需要宿主 root 能力 |
| `--features nesting=1,fuse=1,mknod=1` | fnOS 内部自己还跑 Docker / fuse 挂载 / 建节点 |
| `--rootfs <storage>:16` | 容器系统盘 16G；Web/DB/日志都写在这里 |
| `--ostype debian` | fnOS 用户态基于 Debian；决定 `/etc/inittab` 等兼容行为 |

## 3. 补宿主侧 LXC 配置（pct create 不写这些）

编辑 `/etc/pve/lxc/${CTID}.conf`，追加（按需）：

```conf
lxc.apparmor.profile: unconfined
lxc.seccomp.profile: /var/lib/fnos/lxc/seccomp-fnos.conf      # 可选：自定义白名单
lxc.mount.entry: /var/lib/fnos/lxc/sysblock-202 sys/block none bind,create=dir
```

- `/sys/block` **掩码**：不掩码的话，fnOS 会把宿主所有块设备当成自己的存储并尝试接管 → 危险。
  用一个**空目录** bind 到 `/sys/block`（"可见性 == 透传集合"）。
- GPU 透传（可选）：`lxc.mount.entry: /dev/dri/by-path ...`，并按实际设备加 `lxc.cgroup2.devices.allow`。
- 专属存储卷：不要用宿主系统盘；用你自己的 LV/zvol，通过 `lxc.mount.entry` 挂到容器的 `/vol1` 等路径，
  或在 fnOS Web UI 里初始化（`stor.*`）。本项目的宿主侧存储机制在私有仓 `scripts/stor-manage.sh`
  / `stor-mountdir.sh`（审计 + 回撤）。
- 网卡 MAC：`pct create` 不指定会自动生成；如需固定，加 `hwaddr=XX:XX:...` 到 `--net0`。

## 4. 启动与验证

```bash
pct start "$CTID"
pct exec "$CTID" -- cat /usr/trim/etc/version     # 应为 1.2.1102
pct exec "$CTID" -- systemctl is-system-running    # running / degraded 都可接受
```

浏览器打开 `http://<PVE宿主IP>:5666/`（fnOS Web UI）。默认账号首次启动按 fnOS 引导设置。
容器里 `docker` / `dockermgr` 等服务如果与你宿主的资源冲突，可按需 mask（与 Docker 模式同理）。

## 5. 与 Docker 模式的差异（重要）

| 项 | Docker 模式 | 从 Docker 镜像转出的 LXC |
| --- | --- | --- |
| 启动前提自检 wrapper | ✅ 有（缺项打印并 exit 78） | ❌ **无**：ENTRYPOINT 被 `docker export` 丢弃，直接跑 systemd |
| 失败现象 | 逐条点名 + `EX_CONFIG(78)` | 可能仍是"秒退、零输出"→ 看 `pct start` 输出与 `journalctl` |
| `/sys/fs/cgroup` | `-v ...:rw --cgroupns=host` | PVE 自动处理（cgroup v2） |
| 设备 / 掩码 | `--device` / bind 掩码 | `lxc.mount.entry` / `lxc.cgroup2.devices.allow` |
| 镜像 LABEL | `org.fnos.docker.requires.*` | 不适用（导出时丢失） |
| 补丁与 `.so` 垫片 | ✅ 已烘焙 | ✅ **同一 rootfs，已烘焙** |
| `latest` tag | ISO 构建推进 | 请显式写版本 tag（`-ota` 不推进 `latest`） |

## 6. 注意事项 / 已知限制

1. **`docker export` 不含卷**：数据库/配置在镜像层里是出厂态；fnOS 首次启动会初始化。
   要保留数据就别拿运行中的容器导出，另建卷并在 LXC 里挂载。
2. **`-ota` 镜像的 `dpkg -l` 显示底座版本**（构建法决定），不要据此判断版本；
   以 `/usr/trim/etc/version` 和文件 hash 为准。
3. **原生内核限制**：fnOS 定制内核通道由用户态垫片补齐（ACL / 回收站 / 挂载点魔法位等），
   "文件版本"可用但降级为 close-write 观测；`trimafs` 等专用内核设备通道不可用。详见 Release 里的证据与上游文档。
4. **不要覆盖 entrypoint 的经验不适用 LXC**：LXC 根本没有 entrypoint；但**不要改 `/sbin/init`**。
5. **升级**：重新导出新 tag → 新建 CT（或替换 rootfs，需备份）；不要把 `-ota` 与 ISO 版混用同一个 CT。
6. **一机多容器**：每个 CT 用自己的专属卷和固定 `FNOS_DID`，避免设备会话（`longtoken`）互相污染。

## 7. 参考

- 镜像用法与宿主前提：[README.md](README.md)、[fnos-docker-prereqs.md](fnos-docker-prereqs.md)
- 完整使用/构建/边界：[public-usage.md](public-usage.md)
- 本仓发布流程与 tag 语义：[public-usage.md](public-usage.md) §6 / §6b
