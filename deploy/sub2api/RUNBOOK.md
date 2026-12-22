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

## 2. 备份与异机副本

- 服务器上每天由 cron 执行，也可以手动执行：`sudo bash ops/backup.sh manual`。
- 产物在 `BACKUP_DIR`（默认 `/var/backups/fluxgate-sub2api`），都已用公钥加密：
  - `sub2api-<UTC>-<label>.db.dump.gpg`
  - `.appdata.tgz.gpg`
  - `.counts`
  - `MANIFEST`

  保留 `BACKUP_KEEP_DAYS` 天，至少留最新 3 份。
- 让工作站能拉取（服务器上做一次）：
  ```sh
  sudo groupadd -f fluxgate-backup && sudo usermod -aG fluxgate-backup <SSH 账号>
  # 在 .env 里设 BACKUP_PULL_GROUP=fluxgate-backup
  ```
  之后的加密文件和 MANIFEST 权限为 0640，属组是这个组。
- 工作站（这台 Windows）每天拉取一次，用 Git Bash 运行，存到 `F:\fluxgate-backups\sub2api\`：
  ```sh
  bash /f/workbench/<仓库>/deploy/sub2api/ops/pull-backups.sh fluxgate /f/fluxgate-backups/sub2api
  ```
  - 每个文件按 MANIFEST 核对 sha256。脚本只处理密文，不碰私钥，也从不删除本地文件。日志写在 `pull.log`。
  - 用 Windows 计划任务每天运行一次（不弹窗）：
    ```bat
    schtasks /Create /TN fluxgate-sub2api-pull /SC DAILY /ST 13:00 /TR "\"C:\Program Files\Git\bin\bash.exe\" -lc 'bash /f/workbench/<仓库>/deploy/sub2api/ops/pull-backups.sh'"
    ```
  - 工作站关机时，服务器照常保留本地副本，下次拉取会补齐。
  - `F:\fluxgate-backups\` 只给当前用户访问：
    ```bat
    icacls F:\fluxgate-backups /inheritance:r /grant:r "%USERNAME%:(OI)(CI)F" "SYSTEM:(OI)(CI)F"
    ```

## 3. 恢复演练（每季度一次，用真私钥，业主在场）

- 私钥在 `F:\owner-keys\fluxgate-backup\gnupg`，带口令，见 OWNER-GUIDE B。
- 解密这一步由人执行，业主在 gpg 提示时输入口令。脚本只负责恢复和比较，任何自动任务都不读取私钥。
- 在 Git Bash 里运行（X 是最新一份，从 `F:\fluxgate-backups\sub2api\` 里选）：
  ```sh
  B=/f/fluxgate-backups/sub2api; X=sub2api-<ts>-daily
  gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --pinentry-mode loopback -d $B/$X.db.dump.gpg \
    | wsl -d fg-cutover95 -- bash /mnt/f/workbench/<仓库>/deploy/sub2api/ops/restore-drill.sh /mnt/f/fluxgate-backups/sub2api/$X.counts
  ```
- 解密后的数据流直接进入临时容器，不落成明文文件。脚本会输出镜像名、恢复耗时、每张表在源和恢复后的行数以及比较结果，全部一致时退出码为 0。临时容器、卷和网络都会自动删除。
- 把输出存档作为演练记录，内容包括日期、文件名、耗时、表数和是否一致。
- 隔离栈的演练用它自己的测试密钥（`F:\fluxgate-build-tmp\sub2api-fresh\qa-keys\`），这对密钥只用于测试。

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
4. 在工作站上解密（业主输入口令），经 SSH 管道直接送进 `pg_restore`，不落明文文件：
   ```sh
   gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --pinentry-mode loopback -d X.db.dump.gpg | ssh fluxgate 'cd /opt/fluxgate-sub2api && sudo docker compose exec -T postgres pg_restore -U postgres -d sub2api --no-owner --role=sub2api'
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
| 8 | 服务器 `.env` 里的 `BACKUP_GPG_FPR` 是业主密钥的指纹；工作站 `pull.log` 里有最新一份；按第 3 节演练一次 | 指纹一致；拉取成功；行数全部一致 |
| 站点 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech https://sub2api.fluxgate.tech` | 全部 ok（包括 `/`、各页面、`/site/` 的 CSP 和 nosniff） |

## 8. 监控和告警

- cron 每 5 分钟运行一次 `ops/monitor.sh`，状态变化时通过 `ops/alert.sh` 发 webhook。
  - webhook 是 release bot 的 Orca webhook，URL 只写在 `.env` 的 `ALERT_WEBHOOK_URL` 里。
  - 发送的 JSON 为 `{"host","check","state","time","text"}`，内容不含任何密钥。
- 手动测试：`sudo bash ops/alert.sh manual TEST "test from fluxgate"`。
- 查看日志：
  - `journalctl -t fluxgate-sub2api-monitor`
  - `journalctl -t fluxgate-sub2api-backup`
  - `sudo docker compose logs --since 1h sub2api`

## 9. 隔离 QA 栈（WSL `fg-cutover95`，只用于测试）

| 项目 | 位置 |
| --- | --- |
| 栈目录 | `/root/fluxgate-sub2api`（`.env` 0600） |
| 备份 | `/root/fluxgate-sub2api-backups`（只用于测试的密钥对，私钥在 `F:\fluxgate-build-tmp\sub2api-fresh\qa-keys\`，与生产无关） |
| 直连 | `http://127.0.0.1:18090` |
| QA 前端 | `http://127.0.0.1:18091`，用 `qa/front.conf` 和生产的 `fluxgate-static.conf`、`fluxgate-site-headers.conf`，站点是 main 的构建 |
| 生产 nginx 配置演练 | `fg-qa-prodnginx`（host 网络，自签证书，在 443/80 上跑本分支的 `fluxgate-sub2api.conf` 和 `pool.hardened.conf`）。用 `--resolve fluxgate.tech:443:127.0.0.1 -k` 访问 |
| QA 账号和只读库 | `F:\fluxgate-build-tmp\sub2api-fresh\qa-access\qa-access.env`（只有当前用户可读） |

- QA 栈不连接任何生产数据、凭据或上游。
- 升级、回滚和恢复演练的命令与生产相同。
