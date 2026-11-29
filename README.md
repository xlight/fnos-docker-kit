# fnOS 容器化公开工具链

从飞牛 fnOS **官方 ISO** 或**官方 OTA `.deb` 包组**构建容器镜像的最小公开集
（补丁施加器、版本化补丁集、成像工具、编排器、部署脚本、自测），配合你自己的官方材料使用。
**本仓不含任何 fnOS 二进制**；镜像只由使用者从官方渠道取得的材料构建（见 `toolchain/docs/public-usage.md` §5）。

发布拆成四个单元：**观察**（每天探测新版，只开一条可见状态 Issue）、**搬运**（私有真源提交后自动同步到本仓）、
**发布**（首发机器取证自动发；同版本修正需人工「意图 + 行为」证据）、**构建**（显式声明才出镜像）。

## 当前发布（2026-11-29）

| 载体 | 位置 | 说明 |
| --- | --- | --- |
| 补丁集 Release | `v1.2.1102`（GitHub Latest） | `fnos-1.2.1102.json` + `index.json` + 取证证据 + 出厂指纹 |
| Docker 镜像 | `xlight/fnos-dockermode:1.2.1102-ota` | **deb 通道**：`1.2.1010-ota` 底座 + 1.2.1102 官方 OTA 包组；取证 36/36 ready |
| Docker `latest` | 仍指向最近一次 **ISO 全量**构建 | deb 通道**不推进 `latest`** → 要新版本必须显式写 tag |

**tag 语义**（详见 `toolchain/docs/public-usage.md` §6b）：

- `<ver>`（如 `1.2.1000`）：官方 ISO 全量构建；一次构建内容不变。
- `<ver>-ota`（如 `1.2.1102-ota`）：以更低版本公开镜像为底座 + 官方 OTA `.deb` 覆盖，提前拿到同版本；
  与 ISO 版内容不同（构建法不同），且**永不推进 `latest`**。
- `-ota` 镜像内 `dpkg -l` 仍显示底座版本 —— **不可信**，基线以文件 hash 为准。

自测/开发命令：

```bash
gh workflow run public-watch.yml                                  # 手动触发新版探测
sudo bash toolchain/rehearse-build.sh --version 1.2.1102          # 可选：本地预演
bash toolchain/publish.sh --patchset 1.2.1102 --image 1.2.1102    # 发布 + 显式触发构建
```

每一次发布都带**可公开核验的证据**（校验环境来源、逐站命中数、出厂指纹），随 Release 资产发布。

## 怎么跑起来（Docker）

本仓发布的是 **fnOS 整机镜像**（systemd 作 PID 1 的完整操作系统，不是普通应用容器）。
fnOS 对宿主有**硬性前提**：缺了会在 systemd 初始化阶段**静默**退出（exit 255、容器秒退、`docker logs` 全空）。
新构建的镜像自带**启动前置自检**（入口 wrapper）：缺前提时逐条点名"缺什么/怎么补"，并以 `EX_CONFIG(78)` 退出。

最短可跑命令（无专属存储的“整机”用法；以下端口是 **fnOS 默认值**，按需删减）：

```bash
docker run -d --name fnos \
  --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  -p 5666:5666 \
  -p 2222:22 \
  -p 445:445 \
  -p 139:139 \
  -p 5005:5005 \
  -p 5006:5006 \
  -p 21:21 \
  -p 55536-55899:55536-55899 \
  -p 8200:8200 \
  -p 1900:1900/udp \
  xlight/fnos-dockermode:1.2.1102-ota
```

起来后 Web UI 在 `http://<宿主>:5666/`；SSH 是 `ssh -p 2222 <用户>@<宿主>`（**容器内仍是 22，宿主用 2222 避免和 PVE 自带 sshd 冲突**）。
**生产用法请用带三个卷 + 设备透传的 compose**（`toolchain/fnos_docker_compose.yml`），它 bake 了 `SYS_ADMIN` 白名单、`/sys/block` 掩码、`pgdata/logs/www` 三个卷；**不要照抄最小命令上生产**。

### 默认端口（fnOS 出厂值；需在 `docker run -p` / compose `ports:` 中映射）

| 服务 | 容器端口 | 协议 | 备注 |
| --- | --- | --- | --- |
| Web 管理 | `5666` | TCP | 主入口；HTTPS 通常 `5667`（镜像是否监听以 WebUI 设置为准） |
| SSH / SFTP | `22` | TCP | 建议映射到宿主 `2222`（上面示例）；默认是否启用由 WebUI 的 SSH 开关决定 |
| SMB / CIFS | `445`（兼容 `139`） | TCP | Windows/macOS 文件共享；NetBIOS 名称/数据报另需 UDP `137/138` |
| WebDAV | `5005` / `5006` | TCP | HTTP / HTTPS；WebDAV 服务需在 fnOS WebUI 中手动开启 |
| FTP / FTPS | `21` + `55536–55899` | TCP | 控制端口 + 被动模式数据端口范围；NAT/防火墙后要整段映射 |
| DLNA | `8200` + `1900` | TCP + UDP | `8200` 媒体服务；`1900` 是 SSDP 发现，**只映射 8200 客户端搜不到设备** |
| NFS（默认不启用） | `2049` | TCP/UDP | 容器镜像已 mask NFS 服务，避免多容器 nfsd 死锁；本表仅供排障参考 |

> 端口映射 ≠ 服务启用：SMB/FTP/DLNA/SSH 的开关由 fnOS WebUI 控制；WebDAV 默认需手动开启。
> FTP 是明文协议，SMB/DLNA/SSH 不建议直接暴露到公网；请限制在 LAN/VLAN 或防火墙后。

### 宿主前提（缺硬性项 → 自检点名并退出 78）

| 前提 | 层级 | 判定方式 | 怎么补 |
| --- | --- | --- | --- |
| cgroup 树可写 | 硬性 | 在 `/sys/fs/cgroup` 下试建探测子目录并立即删除 | 加 `-v /sys/fs/cgroup:/sys/fs/cgroup:rw --cgroupns=host` |
| `CAP_SYS_ADMIN` | 硬性 | 读 `/proc/self/status` 的 `CapEff` 位（bit 21） | 加 `--cap-add SYS_ADMIN` 或 `--privileged` |
| 可创建 inotify 实例 | 硬性 | 试创建一个 inotify 实例（用完即关） | 宿主调大 `fs.inotify.max_user_instances` |
| 设备透传 | 软性 | 容器内存在块设备节点 | 用 `--device` 透传专属盘 |
| `/sys/block` 掩码 | 软性 | `/sys/block` 是独立挂载点 | bind 掩码目录到 `/sys/block` |
| pgdata/logs/www 卷 | 软性 | 三个挂载点都在 `/proc/mounts` 里 | pgdata/logs/www 各挂一个卷 |

单一来源：`toolchain/docs/fnos-docker-prereqs.md`。镜像 LABEL `org.fnos.docker.requires.*` 与它一致，CI 会比对。

### 挂载外部硬盘（USB / 外接盘）

fnOS 把外部盘当作**存储设备**管理（不是普通目录）：先让容器看到块设备，再在 fnOS 里挂载/初始化。

**方式 A：`--privileged`（默认最小命令已带）**

privileged 会把宿主 `/dev` 完整带进容器，USB 盘**热插拔后通常直接可见**：

```bash
# 宿主确认设备（插盘后）
lsblk -o NAME,SIZE,FSTYPE,LABEL,UUID,MOUNTPOINTS | grep -v loop
sudo fdisk -l /dev/sdX            # 确认是你要的那块外接盘

# 容器内查看/挂载（fnOS WebUI → 外部设备，或手动）
sudo docker exec fnos sh -c 'ls /dev/sd* /dev/disk/by-id/ 2>/dev/null'
sudo docker exec fnos sh -c 'mkdir -p /vol1/usb1 && mount /dev/sdX1 /vol1/usb1'
```

再在 fnOS WebUI 的「存储空间 / 外部设备」里把它挂到 `/vol1/...` 或初始化为 fnOS 卷。

**方式 B：cap 白名单（compose，不用 privileged）**

在 `toolchain/fnos_docker_compose.yml` 的 `devices:` 下加你的盘（**用稳定路径**）：

```yaml
    devices:
      - /dev/disk/by-id/usb-WD_Elements_3531544B-0:0
      # 或多个分区：
      # - /dev/disk/by-id/usb-...-part1
```

然后 `docker compose up -d`。**`--device`/compose `devices` 是静态的**：启动后新插的盘不会自动出现，需要重启容器；要热插拔就用方式 A（privileged）。

**注意事项**

1. **只透传你自己的外接盘**；绝不要把宿主系统盘、别的 VM/CT 在用的盘（如 `/dev/sda`、`/dev/mapper/pve-*`、`/dev/md*`）透传进容器。
2. 设备名会变（`/dev/sda`→`/dev/sdb`…）；优先用 `/dev/disk/by-id/...` 或 `/dev/disk/by-uuid/...`。
3. 文件系统：ext4 / xfs / exfat / ntfs 等；NTFS/exFAT 需要内核驱动（fnOS 镜像一般自带，写盘前先在 WebUI 确认可写）。
4. 热插拔后先 `sync` / WebUI 里安全弹出，再拔线；直接拔可能损坏文件系统。
5. 在 fnOS WebUI 里选择「初始化」会**清空该盘**——只做你确认要格式化的新盘。
6. LXC 场景不用 Docker：用 `lxc.mount.entry`/PVE 的 `mp` 挂载，或私有仓的 `stor-usb.sh`（USB 身份链 + 掩码 + 容器内 canonical 名）。

### 使用注意事项（必读）

1. **不要覆盖 entrypoint** ✓：`entrypoint` / `command` 都由镜像自带 wrapper 接管；一旦覆盖，前置自检失效，
   又回到"静默 255"。CMD 覆盖（如 `docker run <image> /bin/bash`）会**跳过自检直跑用户命令**（设计如此）。
2. **逃生开关** `FNOS_DOCKER_SKIP_PRECHECK=1`：确认宿主前提齐备、但自检误判时可用；跳过会在持久日志留痕。
3. **自检只在含 wrapper 的新构建镜像里生效** ✓：Hub 的 tag 去重不会重建旧 tag，老 tag 裸跑仍会静默退出。
4. **想留失败证据就别加 `--rm`** ✓：`--rm` 会连容器带 stdout 一起删；落盘日志在 `/var/log/fnos-startup-precheck.log`。
5. **镜像没有 `HEALTHCHECK`** ✓：`docker import` 的 `--change` 不支持该指令；就绪与否看 Web 200，
   `docker ps` 显示 `Up` **不代表就绪** ✓。
6. **卷比 overlay 快一个量级**：不带 `pgdata/logs/www` 卷时 overlay copy-up 极慢（高负载实测 31min 未就绪）。
7. **别用 `dpkg -l` 判断 `-ota` 版本**（见上）；查版本用文件 hash 或 `/usr/trim/etc/version`。
8. **内核相关能力有限**：本镜像跑在原生 Linux 内核上，fnOS 定制内核的部分通道由用户态垫片模拟；
   "文件版本"可用但 degraded 为 **close-write 观测**（文件关闭时生成版本，而非写入前拦截）；
   `trimafs` 等依赖专用内核设备的通道不可用。

### 失败诊断三步

1. `docker logs <容器>` —— 新镜像直接打印缺哪项、怎么补；
2. 容器内 `/var/log/fnos-startup-precheck.log` —— 同样内容落盘（容器删了也还在，前提是 `/var/log` 是卷）；
3. `docker inspect <镜像> --format '{{json .Config.Labels}}'` —— 看镜像声明的宿主前提。

### 实测参考（2026-11，宿主 Docker 26.1.5）

| 项 | 实测 |
|---|---|
| 裸跑 | exit **78** + 逐条点名缺项 |
| 补齐前提后的自检耗时 | **50–130ms**（预算 <1s） |
| 容器起来 → Web 200（带三个卷） | **57–74 秒** |
| 不带卷（overlay copy-up） | 慢一个量级（高负载下 31min 未就绪） |

宿主 Docker 环境的已知坑（reap 卡顿 / 容器 `/tmp` noexec / sudo 清环境 / daemon `exit event` 卡死态等）
见 `toolchain/docs/public-usage.md` §3d。

完整用法（安装 / 构建 / 部署 / 边界 / 免责声明 / 协作规则）见
[toolchain/docs/public-usage.md](toolchain/docs/public-usage.md)。

**只有 Docker 镜像、没有 ISO？** 想把 Hub 上的镜像转成 **PVE LXC 容器**，见
[toolchain/docs/docker-image-to-lxc.md](toolchain/docs/docker-image-to-lxc.md)
（`docker export` → `pct create` → 宿主侧配置 → 验证）。
