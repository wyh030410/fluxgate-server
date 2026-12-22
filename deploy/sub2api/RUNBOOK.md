# sub2api 运维手册

所有命令在生产主机上以 root 执行，目录为 `/opt/fluxgate-sub2api`（即本目录的副本）。方案和理由见 [PLAN.md](PLAN.md)。生产主机只有 2 核、3.8 GB，没有 swap，不在上面构建，只拉取固定的镜像。

## 1. 首次安装

```sh
sudo install -d -m 0750 /opt/fluxgate-sub2api
# 从仓库复制 compose.yml .env.example initdb/ ops/ 到 /opt/fluxgate-sub2api/
cd /opt/fluxgate-sub2api
sudo bash ops/gen-env.sh                      # 写 .env（0600，随机密钥，不打印）
sudo vi .env                                  # 填 ADMIN_EMAIL、BACKUP_GPG_FPR、ALERT_WEBHOOK_URL
sudo docker compose config --images           # 三个镜像都应带 @sha256
sudo docker compose up -d
sudo docker compose ps                        # 三个服务都是 healthy
curl -s http://127.0.0.1:18090/health
sudo install -d -m 0700 /var/backups/fluxgate-sub2api
sudo bash ops/backup.sh manual                # 首次备份
sudo install -m 0644 ops/cron.example /etc/cron.d/fluxgate-sub2api
```

- 管理员初始密码写在 `.env` 的 `ADMIN_PASSWORD` 里，只有 root 可读。
- 登录后台之前，业主本人要先接受合规承诺（PLAN §13）。

## 2. 备份

- 每天由 cron 执行。手动执行：`sudo bash ops/backup.sh manual`。
- 产物在 `BACKUP_DIR`（默认 `/var/backups/fluxgate-sub2api`）：
  - `sub2api-<UTC>-<label>.db.dump.gpg`
  - `.appdata.tgz.gpg`
  - `.counts`
  - `MANIFEST`
- 保留 `BACKUP_KEEP_DAYS` 天，至少留最新 3 份。
- 异地副本只复制密文：`rsync -a /var/backups/fluxgate-sub2api/ <异地目标>/`（目标由业主选，PLAN §19）。

## 3. 恢复演练（在持有私钥的机器上，不在服务器上）

```sh
gpg -d sub2api-<ts>-<label>.db.dump.gpg | bash ops/restore-drill.sh sub2api-<ts>-<label>.counts
```

- 输出镜像名、恢复耗时、每张表在源和恢复后的行数，以及比较结果。全部一致时退出码为 0。
- 临时容器、卷和网络都会自动删除。把输出存档，作为演练记录。

## 4. 真恢复（数据库损坏时）

1. `sudo docker compose stop sub2api`
2. 当前库先改名保留，不删除：
   ```sh
   sudo docker compose exec -T postgres psql -U postgres -c "alter database sub2api rename to sub2api_broken_<UTC>"
   ```
3. 新建空库，属主 `sub2api`：
   ```sh
   sudo docker compose exec -T postgres psql -U postgres -c "create database sub2api owner sub2api"
   ```
4. 在持有私钥的机器上解密，经 SSH 管道直接送进 `pg_restore`，不落明文文件：
   ```sh
   gpg -d X.db.dump.gpg | ssh fluxgate 'cd /opt/fluxgate-sub2api && sudo docker compose exec -T postgres pg_restore -U postgres -d sub2api --no-owner --role=sub2api'
   ```
5. `sudo docker compose start sub2api`，再核对行数：`sudo docker compose exec -T postgres psql -U postgres -d sub2api -At -f - < ops/table-counts.sql`。

## 5. 升级（一条命令）

```sh
sudo bash ops/upgrade.sh weishaw/sub2api:<版本>@sha256:<index digest>
```

- 第一步必定是加密备份；然后在本机生成快照 `sub2api_pre_<UTC>`，换镜像，等待健康。
- 180 秒内不健康就自动回滚。
- 记录写在 `upgrade-history.log`。
- 升级前要先在隔离栈用恢复出的库跑一遍同一条命令（PLAN §2）。

## 6. 回滚（一条命令）

```sh
sudo bash ops/rollback.sh              # 镜像和数据库一起回到升级前
sudo bash ops/rollback.sh --image-only # 只换镜像（升级没有跑迁移时）
```

- 失败的库改名为 `sub2api_failed_<UTC>` 保留，升级后写入的数据只在这个库里。
- 连续两次回滚会被拒绝。
- 快照和 failed 库确认不再需要后，由人工删除（需要业主确认）：
  ```sh
  sudo docker compose exec -T postgres psql -U postgres -c "drop database <name>"
  ```

## 7. 切换前检查（生产，只读）

| 底线 | 命令 | 期望 |
| --- | --- | --- |
| 1 | 外部：`nmap -Pn -p- <公网IP>`；主机：`sudo ss -lntp`；云控制台导出安全组规则 | 只开放 22（限源）、80、443；18090 只在 127.0.0.1；没有 5432 和 6379 |
| 2 | `curl -sI http://fluxgate.tech/`；`echo \| openssl s_client -connect fluxgate.tech:443 -servername fluxgate.tech 2>/dev/null \| openssl x509 -noout -dates -subject` | 301 到 https；证书在有效期内 |
| 3 | `curl -s -o /dev/null -w '%{http_code}' https://fluxgate.tech/api/v1/admin/users`；`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/api/v1/auth/login -H 'content-type: application/json' -d '{}'` | 404；400（登录接口正常） |
| 4–7、10 | `sudo docker compose config --images`；`sudo stat -c '%a %U' .env`；`sudo docker compose exec -T postgres psql -U postgres -Atc "select rolsuper from pg_roles where rolname='sub2api'"` | 都带 digest；`600 root`；`f` |
| 8 | 在业主机器上对最新一份备份做第 3 节的演练；确认异地副本存在 | 行数全部一致 |
| 站点 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech https://sub2api.fluxgate.tech` | 全部 ok（包括 `/`、各页面、`/site/` 的 CSP 和 nosniff） |

## 8. 监控和告警

- cron 每 5 分钟运行一次 `ops/monitor.sh`，状态变化时通过 `ops/alert.sh` 发 webhook。
- 手动测试：`sudo bash ops/alert.sh "test from fluxgate"`。
- 查看日志：
  - `journalctl -t fluxgate-sub2api-monitor`
  - `journalctl -t fluxgate-sub2api-backup`
  - `sudo docker compose logs --since 1h sub2api`

## 9. 隔离 QA 栈（WSL `fg-cutover95`，只用于测试）

| 项目 | 位置 |
| --- | --- |
| 栈目录 | `/root/fluxgate-sub2api`（`.env` 0600） |
| 备份 | `/root/fluxgate-sub2api-backups`（QA 自己的密钥，私钥在 `F:\fluxgate-build-tmp\sub2api-fresh\qa-keys\`） |
| 直连 | `http://127.0.0.1:18090` |
| QA 前端 | `http://127.0.0.1:18091`，用 `qa/front.conf` 和生产的 `fluxgate-static.conf`、`fluxgate-site-headers.conf`，站点是 main 的构建 |
| 生产 nginx 配置演练 | `fg-qa-prodnginx`（host 网络，自签证书，在 443/80 上跑本分支的 `fluxgate-sub2api.conf` 和 `pool.hardened.conf`）。用 `--resolve fluxgate.tech:443:127.0.0.1 -k` 访问 |
| QA 账号和只读库 | `F:\fluxgate-build-tmp\sub2api-fresh\qa-access\qa-access.env`（只有当前用户可读） |

- QA 栈不连接任何生产数据、凭据或上游。
- 升级、回滚和恢复演练的命令与生产相同。
