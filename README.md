# fnOS 容器化公开工具链

把飞牛 **fnOS** 跑成 **Docker 容器 / PVE LXC** 的公开工具链与镜像。
不需要 KVM、不需要整机：一条 `docker pull` 就能得到一个完整的 fnOS。

## 项目能给你什么

- **完整 fnOS 体验**：systemd 整机用户态，Web 管理、文件管理、应用中心、Docker 应用、文件共享、回收站、文件版本。
- **两种载体**：Docker 镜像（`xlight/fnos-dockermode`）与 PVE LXC（同一 rootfs 可转 vztmpl）。
- **原生内核兼容**：fnOS 定制内核通道由用户态垫片补齐（ACL / 回收站 / 挂载点魔法位），宿主不用换内核。
- **可复现构建**：官方 ISO / OTA `.deb` → rootfs → AOB 补丁 → 镜像；每次发布带逐站取证与出厂指纹。
- **公开透明**：补丁集、证据、指纹随 GitHub Release 发布；**不含任何 fnOS 二进制**。

## 快速上手（Docker）

```bash
docker pull xlight/fnos-dockermode:1.2.1102-ota

docker run -d --name fnos \
  --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  -p 5666:5666 \
  xlight/fnos-dockermode:1.2.1102-ota
```

打开 `http://<宿主IP>:5666/`。首次启动约 1–2 分钟；**就绪看 Web 200**，`docker ps` 的 `Up` 不代表就绪。

> 端口映射、外部硬盘、宿主前提、故障排查等细节见
> [toolchain/docs/public-usage.md](toolchain/docs/public-usage.md)。

## 默认端口速查

| 服务 | 端口 |
| --- | --- |
| Web 管理 | `5666`（HTTPS `5667`） |
| SSH / SFTP | `22`（建议宿主映射 `2222`） |
| SMB | `445`（兼容 `139`） |
| WebDAV | `5005` / `5006` |
| FTP / FTPS | `21` + `55536–55899` |
| DLNA | `8200/tcp` + `1900/udp` |

完整映射示例与注意事项见 [public-usage.md](toolchain/docs/public-usage.md) §2.4。

## 宿主前提（硬性）

- cgroup 可写：`-v /sys/fs/cgroup:/sys/fs/cgroup:rw --cgroupns=host`
- `CAP_SYS_ADMIN`：`--privileged` 或 `--cap-add SYS_ADMIN`
- inotify 实例额度未耗尽

软性（生产建议）：设备透传、`/sys/block` 掩码、pgdata/logs/www 三个卷。
单一来源：[fnos-docker-prereqs.md](toolchain/docs/fnos-docker-prereqs.md)。

## 其他用法

- **PVE LXC**：从 Docker 镜像导出 rootfs → `pct create`，见
  [docker-image-to-lxc.md](toolchain/docs/docker-image-to-lxc.md)。
- **自己构建 / 定制**：官方 ISO → `fnos_pipeline.py`；完整流程见
  [public-usage.md](toolchain/docs/public-usage.md)。
- **发布、证据与 tag 语义**：见 [public-usage.md](toolchain/docs/public-usage.md) §5–§6b。

## 边界

- 不含 fnOS 二进制；镜像只由官方材料构建。
- 原生内核下部分能力降级（文件版本为 close-write 观测、`trimafs` 不可用）。
- **不要透传宿主系统盘或别人的盘**；只挂你自己的专属外接盘。