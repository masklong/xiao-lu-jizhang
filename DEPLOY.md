# 阿里云 ECS 部署

`ios/project.yml` 中的 `LEDGER_SERVER` 是真机和发行构建首次登录的默认地址。Debug 模拟器继续预填本机地址。已登录设备始终使用钥匙串中保存的服务地址，变更默认值不会把已有数据或令牌发送到另一台服务器。

## 独占 80 和 443 端口

使用安装了 Docker Engine 和 Compose v2 的 Linux 主机。将子域名的 A 记录指向公网 IP，若存在 AAAA 记录也需确保 IPv6 可访问。中国内地节点需确认域名备案等要求。安全组与防火墙允许 TCP 80、443，SSH 仅允许管理地址，8000 保持关闭。确保 80、443 空闲，已有反向代理时先整合配置，避免中断其他站点。

在服务器项目根目录首次部署时，将示例域名换成实际域名，只填主机名。保持此目录名不变，Compose 根据项目名确定数据库卷。

```bash
# 首次初始化，已有配置时只检查并补齐缺项，避免重置密钥。
if [ ! -e .env ]; then
  umask 077
  printf 'DOMAIN=ledger.example.com\nLEDGER_CREATE_KEY=%s\n' "$(openssl rand -hex 16)" > .env
fi
docker compose config -q
docker compose up -d --build
docker compose ps
docker compose logs --tail=50 proxy api
curl -fsS https://ledger.example.com/api/health
```

家庭私用时请在开放公网前设置独立的 `LEDGER_CREATE_KEY`。未配置时允许任何人创建家庭。只有首次创建家庭需要建家密钥，日常邀请仅分享邀请码。不要将 .env 或未脱敏的 Compose 配置输出提交到仓库。

Caddy 自动申请与续签证书。首次启动需等待健康检查与证书签发。用两台手机创建和加入同一家庭，分别验证新增、修改、删除及刷新。邀请码等同于账本访问凭证，仅在家人间私下传递。建议在阿里云 WAF 对创建和加入接口设置请求频率限制。

## 复用已有的 Caddy 网关

当宿主机已有其他 HTTPS 站点时，使用 `compose.shared.yaml`。它继承 API 的健康检查、只读根目录和账本卷，仅启动 `xiaolu-ledger-api`，不占用宿主机端口。该服务名在网关所连的 Docker 网络内须唯一。

在**全新目录**中准备部署文件并生成受保护的配置。示例中的主机名和网关网络名要替换为实际值。已有目录保留原有配置、项目名和数据卷，不重新生成密钥。

```sh
set -eu
test ! -e .env
umask 077
{
  echo 'DOMAIN=ledger.example.com'
  echo 'GATEWAY_NETWORK=existing_gateway_network'
  echo 'COMPOSE_FILE=compose.shared.yaml'
  printf 'LEDGER_CREATE_KEY=%s\n' "$(openssl rand -hex 16)"
} > .env
docker compose config -q
docker compose up -d --build --wait xiaolu-ledger-api
docker compose ps
```

将仓库的 `Caddyfile` 作为独立站点片段导入已有网关。把 `{$DOMAIN}` 渲染为指定域名，把 `{$LEDGER_UPSTREAM:api:8000}` 渲染为 `xiaolu-ledger-api:8000`，或在网关进程中设置这两个变量。项目的 .env 不会自动传给独立网关。保留 `/api` 前缀以及认证、版本和条件请求头。替换前备份原片段，比较适配后的配置，确保只改目标站点，验证通过后热加载。若域名切换失败，恢复原片段和原服务并复验。

确认 HTTPS 首页显示小鹿记账、`/api/health` 返回正常、匿名读取 `/api/workspace` 返回 401，建家密钥缺失时返回 403。用临时家庭验证两名成员的同步及版本冲突，验收后注销临时成员和临时家庭。公网测试还需从客户端实际访问，服务器本机健康检查无法代替。

共享网关模式下用 `./backup.sh xiaolu-ledger-api` 备份。下文恢复命令中的服务名 `api` 也替换为 `xiaolu-ledger-api`。切换服务时先核对数据库版本，在使用支持该版本的服务端代码前不要回退镜像或覆盖原卷。

## 备份和升级

在项目目录运行 `./backup.sh`，脚本使用 SQLite 在线备份并校验完整性。可在有 Docker 权限的用户 crontab 中设置每日任务，调整路径与时区。

```cron
15 3 * * * /opt/ledger/backup.sh
```

备份包含家庭隐私。定期加密复制到异机，检查任务结果、剩余空间与保留期限。升级前备份并核对 [数据迁移说明](backend/API.md#从首版升级)，更新代码后运行 `docker compose up -d --build` 并复查健康接口。切勿执行 `docker compose down -v`，它会删除数据卷。

## 恢复到新项目

把相同版本源码和 .env 放到新目录，确保使用全新 Compose 项目名与空卷。先在新目录执行以下命令，替换备份路径。目标数据库存在时命令会拒绝写入。

```bash
docker compose build api
docker compose run --rm -T api python -c '
import os, sys, shutil, sqlite3
path = os.environ["DB_PATH"]
with open(path, "xb") as f:
    shutil.copyfileobj(sys.stdin.buffer, f)
db = sqlite3.connect(path)
assert db.execute("pragma integrity_check").fetchall() == [("ok",)]
assert db.execute("select count(*) from sqlite_master where type=?", ("table",)).fetchone()[0]
' < /absolute/path/to/backup.db
```

检查成功后再停止旧项目，启动新项目并验证账目。保留旧卷以便回退。

## 本地部署验收

使用 Docker Compose v2.24.4 或更新版本，在源码根目录执行 `./verify-deployment.sh`。脚本新建独立 Compose 项目，不发布端口。它在容器网络内信任本次生成的 Caddy 本地根证书，通过 HTTPS 创建测试家庭并记账，在线备份后恢复到另一块空数据卷，核对完整性和原始记录。退出时清理测试卷。此检查不覆盖公网域名解析、安全组或公网证书签发。

若 Docker 主机配置了 HTTP 代理，需保留代理容器的 NO_PROXY 和 no_proxy 设置，避免向外部代理转发内网 API 请求。
