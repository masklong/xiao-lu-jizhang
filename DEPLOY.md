# 阿里云 ECS 部署

`ios/project.yml` 中的 `LEDGER_SERVER` 是真机和发行构建首次登录的默认地址。Debug 模拟器继续预填本机地址。已登录设备始终使用钥匙串中保存的服务地址，变更默认值不会把已有数据或令牌发送到另一台服务器。

仅使用 iPhone 本机账本无需部署服务。云端 HTTP 入口已迁入 FastAPI + Uvicorn，镜像按 `backend/requirements.txt` 安装依赖。继续通过 `python -Bu server.py` 启动单实例，保留启动时的数据库校验、限流及健康检查。更新时重建镜像，保持现有挂载与反向代理。第二阶段使用云端 v9。先停写备份，再更新网关和服务，确认权限生效后升级客户端。禁止让旧镜像读写新库。手机端的加密备份与服务器备份分别管理。

升级前备份数据库。版本 8 增加支出拆分表，旧流水不变。先更新服务，再更新客户端，旧客户端会把拆分金额全部归入首项分类。版本 7 新增待办计划和处理记录，升级后检查健康接口与原有账目。完整恢复待办需要数据库备份，Excel 仅包含已生成的流水。版本 6 在版本 5 的空间设置上增加图标，并将二级收入转成独立一级分类。首次启动后核对收入金额、分类名称和历史一级支出。先更新服务，再更新客户端。镜像构建会安装 `backend/requirements.txt` 中的 Excel 和图片校验依赖。反向代理需同步更新 `Caddyfile`，允许普通及关联家庭的 Excel 预览和导入请求上传 8 MiB 文件，其他 API 的服务端请求体上限仍为 16 KiB。

## 先准备独立数据盘

两个 Compose 配置均要求提供 `LEDGER_DATA_DIR`，将其中的 `ledger.db` 挂载到容器。部署服务只打开已有数据库，缺少目录、文件或账本表会启动失败。开发脚本仍用本机测试库。

1. 选择独立的持久化块存储，**关闭随实例释放**，记录云盘 ID、文件系统 UUID 和可用区。挂载到 `/mnt/ledger`，配置按 UUID 自动挂载并让 Docker 在挂载之后启动。使用支持 SQLite 文件锁的本地文件系统，单机读写。不要格式化已有盘。
2. 首次准备空盘时执行 `mountpoint -q /mnt/ledger && sudo install -d -m 700 -o 10001 -g 10001 /mnt/ledger/data`。数据目录只供记账服务使用。下文示例均使用此路径。
3. **已有 Docker 卷迁移**时，更新配置和代码前先停止外部写入，用旧项目的 `./backup.sh` 获取一致性备份并异机保存，停止旧服务，保留原卷。按下文配置新项目，跳过空库初始化，按「恢复到新项目」导入备份。核对家庭、流水和余额后再放开写入。
4. **更换服务器**时，先确认旧机停止写入，卸载并重新挂载同一块保留盘，核对云盘 ID、挂载和文件权限。使用原域名及配置直接启动服务，无需重新初始化或导入。销毁旧实例前验证新机登录和读写。应用无法控制云平台的磁盘删除策略，必须另存异机备份。

## 独占 80 和 443 端口

使用安装了 Docker Engine 和 Compose v2 的 Linux 主机。将子域名的 A 记录指向公网 IP，若存在 AAAA 记录也需确保 IPv6 可访问。中国内地节点需确认域名备案等要求。安全组与防火墙允许 TCP 80、443，SSH 仅允许管理地址，8000 保持关闭。确保 80、443 空闲，已有反向代理时先整合配置，避免中断其他站点。

在服务器项目根目录首次部署时，将示例域名换成实际域名，只填主机名。数据库位置由独立盘目录决定。

```bash
# 首次初始化，已有配置时只检查并补齐缺项。
if [ ! -e .env ]; then
  umask 077
  printf 'DOMAIN=ledger.example.com\nLEDGER_DATA_DIR=/mnt/ledger/data\n' > .env
fi
docker compose config -q
docker compose build api
# 仅首次空库执行以下两行。已有库和迁移场景跳过。
mountpoint -q /mnt/ledger || exit 1
docker compose run --rm -T api python -c 'import os; from xiaolu import database; path=os.environ["DB_PATH"]; open(path,"xb").close(); database.initialize(path)'
docker compose up -d --build
docker compose ps
docker compose logs --tail=50 proxy api
curl -fsS https://ledger.example.com/api/health
```

任何能访问服务的人都可注册个人账号或创建新家庭，不能据此读取已有账本。私用部署建议在网关限制访问来源，并对注册和登录限流。应用分发方式无法限制公网 API 访问。

Caddy 自动申请与续签证书。首次启动需等待健康检查与证书签发。用两台手机创建和加入同一家庭，分别验证新增、修改、删除及刷新。邀请码可授予创建者设置的业务权限，默认可共同记账，仅在家人间私下传递。建议在阿里云 WAF 对创建和加入接口设置请求频率限制。

## 复用已有的 Caddy 网关

当宿主机已有其他 HTTPS 站点时，使用 `compose.shared.yaml`。它继承 API 的健康检查、只读根目录和数据盘挂载，仅启动 `xiaolu-ledger-api`，不占用宿主机端口。该服务名在网关所连的 Docker 网络内须唯一。

在**全新目录**中准备部署文件并生成受保护的配置。示例中的主机名和网关网络名要替换为实际值。已有目录保留原有配置，添加独立数据盘目录。

```sh
set -eu
test ! -e .env
umask 077
{
  echo 'DOMAIN=ledger.example.com'
  echo 'GATEWAY_NETWORK=existing_gateway_network'
  echo 'COMPOSE_FILE=compose.shared.yaml'
  echo 'LEDGER_DATA_DIR=/mnt/ledger/data'
} > .env
docker compose config -q
docker compose build xiaolu-ledger-api
# 仅首次空库执行以下两行。已有库和迁移场景跳过。
mountpoint -q /mnt/ledger || exit 1
docker compose run --rm -T xiaolu-ledger-api python -c 'import os; from xiaolu import database; path=os.environ["DB_PATH"]; open(path,"xb").close(); database.initialize(path)'
docker compose up -d --build --wait xiaolu-ledger-api
docker compose ps
```

将仓库的 `Caddyfile` 作为独立站点片段导入已有网关。把 `{$DOMAIN}` 渲染为指定域名，把 `{$LEDGER_UPSTREAM:api:8000}` 渲染为 `xiaolu-ledger-api:8000`，或在网关进程中设置这两个变量。项目的 .env 不会自动传给独立网关。保留 `/api` 前缀以及认证、版本和条件请求头。替换前备份原片段，比较适配后的配置，确保只改目标站点，验证通过后热加载。若域名切换失败，恢复原片段和原服务并复验。

确认 HTTPS 首页显示小鹿记账、`/api/health` 返回正常、匿名读取 `/api/workspace` 返回 401，仅凭昵称可创建新家庭。用临时家庭验证两名成员的同步及版本冲突，验收后注销临时成员和临时家庭。公网测试还需从客户端实际访问，服务器本机健康检查无法代替。

共享网关模式下用 `./backup.sh xiaolu-ledger-api` 备份。下文恢复命令中的服务名 `api` 也替换为 `xiaolu-ledger-api`。切换服务时先核对数据库版本，在使用支持该版本的服务端代码前不要回退镜像或覆盖原卷。

## 备份和升级

### 云端 v9

1. 在入口暂停外部访问和写入，等待在途操作结束。用原服务在线备份，独立保存上个镜像、配置及卷，记录备份时间、版本和文件摘要。在隔离目录校验 `PRAGMA integrity_check` 返回 ok，`PRAGMA foreign_key_check` 无行。记录每个空间的主账本、成员 ID、关联、历史流水及分类拆分数量和收入支出整数分。备份含个人密码及令牌摘要，禁止公开或直接用作开发样本。
2. 先在隔离副本试升。保持 `LEDGER_REQUIRE_EXISTING=1`，只允许新服务单实例连接该副本，不得执行空库初始化。启动会在写事务中完成历史升级和 v9 回填，校验失败则回滚。核对 `PRAGMA user_version` 为 9、健康接口、外键、金额和关系。每个个人身份恰有一个账号，每个家庭一份资料，每个成员一份授权，关联成员不生成独立会话。旧令牌一次性转会话，个人和独立家庭分别从迁移起算 90 和 365 天。
3. 正式切换同样先保持入口关闭。同步更新 Caddyfile。带和不带家庭前缀的 `/copies`、Excel 上传上限为 8 MiB，其他 JSON 仍为 16 KiB。核对代理不缓存带凭据的响应，不记录请求体、Authorization 和家庭码。验证设备独立撤销、跨家庭拒绝、无财务成员旧接口返回 403、账目读写和复制回查。保持系统时间准确。健康接口仅证明库结构可读。
4. 完成验证后再开放。客户端从旧钥匙串读取原令牌。旧客户端只能访问保留全部原业务能力的空间。服务端进程总量限制为每分钟 60 次认证，另有按账号每分钟 10 次的注册、登录和密码重设额度。公网入口仍需按可信来源限流。

**回退条件**　迁移失败保持停写，校验原库完整后可恢复原镜像。若迁移已成功但尚未放行任何业务写入，可切回完整的升级前镜像、配置与备份，保留故障卷。开放过 v9 的环境优先修复新版。直接恢复 v8 会丢失新增数据并恢复被撤销的权限。恢复任何历史备份都可能复活登录、邀请码、密钥、旧密码或已删除的成员。保持隔离，逐项对账新增和删除、成员授权、管理转移、复制回执及凭据变更，作废不能确认的会话并通过可信原身份重建授权。无法核实就不放行。禁止删新表、手改 user_version 或用旧服务代替权限校验。


在项目目录运行 `./backup.sh`，脚本使用 SQLite 在线备份并校验完整性。可在有 Docker 权限的用户 crontab 中设置每日任务，调整路径与时区。

```cron
15 3 * * * /opt/ledger/backup.sh
```

备份包含家庭隐私。定期加密复制到异机，检查任务结果、剩余空间与保留期限。升级前备份并核对 [数据迁移说明](backend/API.md#从首版升级)，更新代码后运行 `docker compose up -d --build` 并复查健康接口。切勿执行 `docker compose down -v`，它会删除项目管理的卷（包括证书）。

## 恢复到新项目

把相同版本源码和 .env 放到新目录，确保使用独立数据盘上的空目录并核对挂载。先在新目录执行以下命令，替换备份路径。目标数据库存在时命令会拒绝写入。

```bash
docker compose build api
docker compose run --rm -T api python -c '
import os, sys, shutil, sqlite3
path = os.environ["DB_PATH"]
with open(path, "xb") as f:
    shutil.copyfileobj(sys.stdin.buffer, f)
db = sqlite3.connect(path)
assert db.execute("pragma integrity_check").fetchall() == [("ok",)]
assert not db.execute("pragma foreign_key_check").fetchall()
assert db.execute("select count(*) from sqlite_master where type=?", ("table",)).fetchone()[0]
' < /absolute/path/to/backup.db
```

检查成功后再停止旧项目，启动新项目并验证账目。保留旧卷以便回退。

## 本地部署验收

使用 Docker Compose v2.24.4 或更新版本，在源码根目录执行 `./verify-deployment.sh`。脚本新建独立 Compose 项目，不发布端口。它在容器网络内信任本次生成的 Caddy 本地根证书，通过 HTTPS 创建测试家庭并记账，在线备份后恢复到另一块空数据卷，核对完整性、原始账目、账户、预算、会话、权限和复制回执。退出时清理测试卷。此检查不覆盖公网域名解析、安全组或公网证书签发。

若 Docker 主机配置了 HTTP 代理，需保留代理容器的 NO_PROXY 和 no_proxy 设置，避免向外部代理转发内网 API 请求。
