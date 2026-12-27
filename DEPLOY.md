# 阿里云 ECS 部署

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
