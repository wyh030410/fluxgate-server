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
- 让工作站能拉取（服务器上做一次）。拉取用专用账号 `fluxgate-pull`：没有 sudo，只能 SFTP，只在 `fluxgate-backup` 组里：
  ```sh
  sudo groupadd -f fluxgate-backup
  sudo useradd -m -s /usr/sbin/nologin -G fluxgate-backup fluxgate-pull     # 不加进 sudo 组
  sudo install -d -m 0700 -o fluxgate-pull -g fluxgate-pull /home/fluxgate-pull/.ssh
  # 把工作站新生成的公钥（见下）写进 /home/fluxgate-pull/.ssh/authorized_keys（0600，属主 fluxgate-pull）
  sudo tee /etc/ssh/sshd_config.d/60-fluxgate-pull.conf >/dev/null <<'CONF'
  Match User fluxgate-pull
      ForceCommand internal-sftp -R
      AllowTcpForwarding no
      X11Forwarding no
      PermitTTY no
  CONF
  sudo sshd -t && sudo systemctl reload ssh
  # 在 .env 里设 BACKUP_PULL_GROUP=fluxgate-backup
  ```
  之后的加密文件、`.counts` 和 MANIFEST 权限为 0640，属组是这个组。检查：`sudo -l -U fluxgate-pull` 显示不能运行 sudo；用这个账号 `ssh` 登录得不到 shell。
- 工作站上为拉取单独生成一把 key，不用运维账号和 `~/.ssh/fluxgate`：
  ```sh
  ssh-keygen -t ed25519 -N '' -C fluxgate-backup-pull -f ~/.ssh/fluxgate-backup-pull
  cat >> ~/.ssh/config <<'CONF'
  Host fluxgate-backup-pull
      HostName <服务器地址>
      User fluxgate-pull
      IdentityFile ~/.ssh/fluxgate-backup-pull
      IdentitiesOnly yes
  CONF
  ```
- 工作站（这台 Windows）每天拉取一次，用 Git Bash 运行，存到 `F:\fluxgate-backups\sub2api\`：
  ```sh
  bash /f/workbench/<仓库>/deploy/sub2api/ops/pull-backups.sh fluxgate-backup-pull /f/fluxgate-backups/sub2api
  ```
  - 只拉 MANIFEST 里列出、且名字符合固定格式的文件（不接受 `/` 和 `..`），每个文件（包括 `.counts`）都按 MANIFEST 核对 sha256（安全复核 S7）。读不到 MANIFEST 或文件列表、有被拒或校验失败的文件时，退出码非零。脚本只处理密文，不碰私钥，也从不删除本地文件。日志写在 `pull.log`。
  - 负面测试（不连网，替身服务器）：`bash ops/test/pull-backups-test.sh`，应显示 `pass=10 fail=0`。启用定时任务之前先跑一次。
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
- 开始前确认 gpg-agent 不缓存口令（安全复核 S5）：`cat /f/owner-keys/fluxgate-backup/gnupg/gpg-agent.conf` 应为 `default-cache-ttl 0` 和 `max-cache-ttl 0` 两行；不是就先按 OWNER-GUIDE B 第 1 步写好，再 `gpgconf --homedir /f/owner-keys/fluxgate-backup/gnupg --kill gpg-agent`。
- 解密这一步由人执行，业主在 gpg 提示时输入口令。脚本只负责恢复和比较，任何自动任务都不读取私钥。
- 在 Git Bash 里运行（X 是最新一份，从 `F:\fluxgate-backups\sub2api\` 里选）：
  ```sh
  B=/f/fluxgate-backups/sub2api; X=sub2api-<ts>-daily
  gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --pinentry-mode loopback -d $B/$X.db.dump.gpg \
    | wsl -d fg-cutover95 -- bash /mnt/f/workbench/<仓库>/deploy/sub2api/ops/restore-drill.sh /mnt/f/fluxgate-backups/sub2api/$X.counts
  ```
- 演练结束后马上运行 `gpgconf --homedir /f/owner-keys/fluxgate-backup/gnupg --kill gpg-agent`，不论成功与否。
- 解密后的数据流直接进入临时容器，不落成明文文件。恢复用 `--no-owner --no-privileges`，所以备份里指向其他角色（例如 QA 只读账号）的授权不会让演练失败。脚本会输出镜像名、恢复耗时、每张表在源和恢复后的行数以及比较结果；全部一致时退出码为 0，有任何不一致时为 1（安全复核 S3，`ops/test/restore-drill-test.sh` 验证）。临时容器、卷和网络都会自动删除。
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
   gpgconf --homedir /f/owner-keys/fluxgate-backup/gnupg --kill gpg-agent
   ```
   如果 `pg_restore` 因为缺少某个角色而报错，加上 `--no-privileges`，恢复后再按需授权。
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
- **快照比当前配置旧时，完整回滚会被拒绝**（QA 演练 D2）：脚本先比较快照时间和库里最近一次后台或设置修改的时间（`ops/admin-change-time.sql`：settings、groups、channels、价卡、accounts 等）。快照更旧时不做任何改动就退出。这时先做一次备份（`sudo bash ops/backup.sh manual`），再决定：
  - `sudo bash ops/rollback.sh --image-only`：只换镜像，保留当前库；
  - `sudo bash ops/rollback.sh --accept-older-snapshot`：确实要回到快照，快照之后的后台配置会丢失（仍保留在 `sub2api_failed_<UTC>` 里）。
- 快照不存在时也在停应用之前退出，不做任何改动。
- 快照和 failed 库确认不再需要后，由人工删除（需要业主确认）：
  ```sh
  sudo docker compose exec -T postgres psql -U postgres -c "drop database <name>"
  ```

## 7. 切换前检查（生产，只读）

| 底线 | 命令 | 期望 |
| --- | --- | --- |
| 1 | 外部：`nmap -Pn -p- <公网IP>`；主机：`sudo ss -lntp`；云控制台导出安全组规则 | 只开放 22（限源）、80、443；18090 只在 127.0.0.1；没有 5432 和 6379 |
| 1（22 限源） | 从**不在** allow-list 的来源（例如手机热点）：`nc -vz -w 5 <公网IPv4> 22`；主机有 IPv6 时再测 `nc -6 -vz -w 5 <公网IPv6> 22` | 超时或拒绝；从 allow-list 来源能连上（安全复核 S6） |
| 2 | `curl -sI http://fluxgate.tech/`；`echo \| openssl s_client -connect fluxgate.tech:443 -servername fluxgate.tech 2>/dev/null \| openssl x509 -noout -dates -subject` | 301 到 https；证书在有效期内 |
| 2（证书校验） | 不加 `-k`：`curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://fluxgate.tech/`，对 `https://sub2api.fluxgate.tech/` 再做一次 | `200 0` 和 `403 0`：证书链和主机名都校验通过（S6） |
| 3 | `curl -s -o /dev/null -w '%{http_code}' https://fluxgate.tech/api/v1/admin/users`；`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/api/v1/auth/login -H 'content-type: application/json' -d '{}'` | 404；400（登录接口正常） |
| 3（管理域名） | 从外部：`for p in / /login /admin/users /api/v1/admin/users /api/v1/auth/login /health; do curl -s -o /dev/null -w "%{http_code} $p\n" https://sub2api.fluxgate.tech$p; done` | 全部 403（安全复核 S1）。管理员只通过 SSH 隧道 `ssh -N -L 18090:127.0.0.1:18090 fluxgate` 访问 `http://127.0.0.1:18090/` |
| 4 | 弱口令：`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/api/v1/auth/login -H 'content-type: application/json' -d '{"email":"<ADMIN_EMAIL>","password":"admin123"}'`；安装向导：`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/setup/install`；管理员口令长度：`sudo awk -F= '/^ADMIN_PASSWORD=/{print length($2)}' .env` | 401；404；64（gen-env 生成的 64 位十六进制，S6） |
| 4–7、10 | `sudo docker compose config --images`；`sudo stat -c '%a %U' .env`；`sudo docker compose exec -T postgres psql -U postgres -Atc "select rolsuper from pg_roles where rolname='sub2api'"` | 都带 digest；`600 root`；`f` |
| 7（nginx canary） | `c=canary-$(date +%s)`；`curl -s -o /dev/null "https://fluxgate.tech/v1/models?key=$c"`；`curl -s -o /dev/null "http://fluxgate.tech/?key=$c"`；然后在主机上 `sudo grep -rc "$c" /var/log/nginx/` | 每个日志文件计数都是 0（查询串不进日志，80 端口也一样，S2/S6） |
| 8 | 服务器 `.env` 里的 `BACKUP_GPG_FPR` 是业主密钥的指纹；工作站 `pull.log` 里有最新一份；按第 3 节演练一次 | 指纹一致；拉取成功；行数全部一致 |
| 8（无私钥） | `sudo sh -c 'for h in /root $(getent passwd \| cut -d: -f6 \| sort -u); do g=$h/.gnupg; ls -A $g/private-keys-v1.d 2>/dev/null \| sed "s\|^\|$g: \|"; [ -s $g/secring.gpg ] && echo "$g/secring.gpg"; done'` | 没有输出（安全复核 S4；`ops/backup.sh` 每次也会检查，发现就失败并告警） |
| 8（拉取账号） | `sudo -l -U fluxgate-pull`；`ssh fluxgate-backup-pull true` | 不能运行 sudo；没有 shell（只允许 SFTP） |
| 下载（切换当天，桌面安装包放好后） | `curl -s -o /dev/null -w '%{http_code}\n' https://fluxgate.tech/download/<安装包文件名>`；`curl -s https://fluxgate.tech/download/SHA256SUMS.txt`；`curl -s https://fluxgate.tech/download/<安装包文件名> \| sha256sum` | 200；200；算出的哈希和 SHA256SUMS.txt 里这个文件的一行一致（web 测试 2026-12-22：隔离栈上还是 404，因为安装包在切换当天才放） |
| 流式（切换当天，真实上游） | 用测试 key 请求一段长回复，经 nginx：`curl -N -sS -o /tmp/stream.txt -w 'ttfb=%{time_starttransfer} total=%{time_total}\n' https://fluxgate.tech/v1/messages -H "x-api-key: $KEY" -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' -d '{"model":"claude-haiku-4-5-20251001","max_tokens":1500,"stream":true,"messages":[{"role":"user","content":"Count from 1 to 300, one number per line."}]}'`；再用 `curl -N ... \| while IFS= read -r l; do date +%s.%N; done \| awk 'NR==1{a=$1} {b=$1} END{print "first",a,"last",b}'` 记录第一块和最后一块到达的时间 | 首字节时间远小于总时间，各块陆续到达，不是最后一次性到达（`proxy_buffering off`）；记录 ttfb 和 total |
| 站点 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech https://sub2api.fluxgate.tech` | 全部 ok（包括 `/`、各页面、`/site/` 的 CSP 和 nosniff；管理域名的行默认都期望 403） |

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

## 10. 切换当天：从切站到新客户端可下载

目标：官网切到新站之后，新客户端尽快可以下载，中间的空档越短越好。安装包、`SHA256SUMS.txt` 和 `latest.json` 都提前准备，发布只是一次移动。

1. **提前（切换前一天或更早）**：把桌面给的三个文件放到主机的暂存目录，和发布目录在同一个文件系统上，这样发布时的 `mv` 是原子的：
   ```sh
   sudo install -d -m 0755 -o root -g root /var/www/fluxgate/download /var/www/fluxgate/downloads/fluxgate-agent
   sudo install -d -m 0750 -o root -g www-data /var/www/fluxgate/.staging-download
   # 复制 <安装包>.exe、SHA256SUMS.txt、latest.json 到 .staging-download/，然后：
   cd /var/www/fluxgate/.staging-download && sha256sum -c SHA256SUMS.txt && jq -e . latest.json >/dev/null && echo staged-ok
   sudo chmod 0644 /var/www/fluxgate/.staging-download/*
   ```
   目录属主 root，文件 0644，nginx（www-data）只读。`.staging-download` 不在任何 nginx location 里（以点开头，静态规则不匹配），外部访问不到。
2. **切站**（PLAN §18 第 7 步）：确认官网和 `/v1` 正常（RUNBOOK §7 的站点和流式检查）。
3. **发布**（紧接着做，一次移动）：
   ```sh
   cd /var/www/fluxgate/.staging-download
   sudo mv <安装包>.exe SHA256SUMS.txt /var/www/fluxgate/download/
   sudo mv latest.json /var/www/fluxgate/download/latest.json   # 最后放：旧客户端看到它才会去下载
   ```
   如果桌面要求 `/downloads/fluxgate-agent/` 也有一份，按同样顺序放到那里。
4. **检查**：
   ```sh
   sh tools/deploy-check/download-check.sh https://fluxgate.tech
   ```
   应全部 ok：`latest.json` 为 200、`application/json`、合法 JSON；`SHA256SUMS.txt` 为 200；列出的每个文件为 200 且哈希一致；缺文件返回 404。再用旧客户端确认它能发现新版本（步骤以桌面提供的为准）。
5. **失败时**：把 `latest.json` 移回暂存目录（旧客户端就不会去下载），其余文件留着，修好后重新执行第 3、4 步。不删除任何文件。
6. 切换日 + 30 天：删除 `fluxgate-sub2api.conf` 里 `/api/v1/desktop/token` 的临时 401 规则（PLAN §16），`nginx -t` 后 reload。
