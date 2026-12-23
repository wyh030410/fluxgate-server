# sub2api 运维手册

所有命令在生产主机上以 root 执行，目录为 `/opt/fluxgate-sub2api`（即本目录的副本）。方案和理由见 [PLAN.md](PLAN.md)。生产主机只有 2 核、3.8 GB，没有 swap，不在上面构建，只拉取固定的镜像。

## 1. 首次安装

**未取得所有者明确切换确认，自第 0 步起禁止对正式服务器操作，不删数据、不停旧服务。**（PLAN §18）

```sh
sudo install -d -m 0750 /opt/fluxgate-sub2api
# 从仓库复制 compose.yml .env.example initdb/ ops/ 到 /opt/fluxgate-sub2api/
cd /opt/fluxgate-sub2api
sudo sh ops/gen-env.sh <业主的管理员邮箱>      # 写 .env（0600，随机密钥，不打印）；邮箱写进 ADMIN_EMAIL
sudo vi .env                                  # 填 BACKUP_GPG_FPR、ALERT_WEBHOOK_URL、UPSTREAM_HOSTS
sudo docker compose config --images           # 三个镜像都应带 @sha256
sudo docker compose up -d
sudo docker compose ps                        # 三个服务都是 healthy
curl -s http://127.0.0.1:18090/health
sudo install -d -m 0700 /var/backups/fluxgate-sub2api
sudo bash ops/backup.sh manual                # 首次备份
sudo install -m 0644 ops/cron.example /etc/cron.d/fluxgate-sub2api
# 管理隧道入口 127.0.0.1:18092（第一步就要用，早于切站；安全复核 4600c35）。在仓库的 deploy/sub2api-cutover/ 里：
sudo install -m 0644 nginx/fluxgate-limits.conf /etc/nginx/conf.d/fluxgate-limits.conf
sudo install -m 0644 nginx/fluxgate-no-cred-query.conf /etc/nginx/snippets/fluxgate-no-cred-query.conf
sudo install -m 0644 nginx/fluxgate-admin-tunnel.conf /etc/nginx/sites-available/fluxgate-admin-tunnel
sudo ln -s /etc/nginx/sites-available/fluxgate-admin-tunnel /etc/nginx/sites-enabled/fluxgate-admin-tunnel
sudo nginx -t && sudo systemctl reload nginx
curl -sI http://127.0.0.1:18092/login | grep -ci '^content-security-policy:'   # 2（nginx 的一条和 sub2api 的 nonce 一条）
sudo ss -lntp | grep 18092                     # 只在 127.0.0.1
```

撤回第 0 步的 nginx 改动（`nginx -t` 失败，或者要撤回时；安全复核 58f99bf）。`nginx -t` 失败时不会 reload，现网不受影响，但文件留着的话，之后 nginx 或主机重启、证书续期的 reload 都会失败，所以必须撤掉：
```sh
sudo rm -f /etc/nginx/sites-enabled/fluxgate-admin-tunnel /etc/nginx/conf.d/fluxgate-limits.conf && sudo nginx -t && sudo systemctl reload nginx
```
**切站之后不能这样做**：那时公网站点 `fluxgate-sub2api.conf` 用着 `fluxgate-limits.conf` 里的限流区、日志格式和 map，删掉它 nginx 就起不来。切站后要停用隧道，只删 `sites-enabled/fluxgate-admin-tunnel` 这一个链接。

**第 0 步结束时的监听检查**（安全复核：第 0 步和第 1 步之间新栈可以空放一夜，前提是这项检查通过；输出记进上线确认单）：
1. 在服务器上 `sudo ss -ltnp`：新增的监听只有 `127.0.0.1:18090` 和 `127.0.0.1:18092`；postgres、redis、sub2api 的容器都不在 `0.0.0.0`、`[::]` 或公网地址上监听。Docker 发布的端口绕过 ufw，所以只看 ufw 不够。
2. 从服务器外面（例如工作站），连服务器公网地址的 18090 和 18092，5 秒超时，两个都必须失败；443 上的 https 仍返回旧站：
   ```sh
   for p in 18090 18092; do curl -s -o /dev/null --connect-timeout 5 -m 5 "http://<服务器公网地址>:$p/" && echo "FAIL $p open" || echo "ok $p closed"; done
   # 服务器有公网 IPv6 地址时，对它同样探测 18090 和 18092（地址写成 [<IPv6>]）；也可以用 nc -z -w 5 <地址> <端口> 做端口测试，连上就是失败
   curl -sI https://fluxgate.tech/ | head -1            # 200，仍是旧站
   ```
3. `.env` 和备份文件仍只有 root 可读：`sudo stat -c '%a %U:%G %n' /opt/fluxgate-sub2api/.env /var/backups/fluxgate-sub2api/*`，`.env` 是 0600 root，备份是 0600 root（设置了工作站拉取组时是 0640 root:<拉取组>，第 2 节）。
4. 业主第 1 步之前不打开 SSH 隧道。
5. 只要有任何公网监听：当晚之前 `sudo docker compose down`，再执行上面撤回第 0 步的命令，然后报告，不留到第二天。

- 管理隧道入口是单独的站点文件 `fluxgate-admin-tunnel.conf`，在这里（PLAN §18 第 0 步）就启用，业主第 1 步登录新后台走它（OWNER-GUIDE A）；它不依赖公网站点文件，切站前后都一样（deploy-check 分别和现网站点的替身、和 `fluxgate-sub2api.conf` 一起启动它来测）。它需要的 `fluxgate-limits.conf` 这时就放进 `conf.d`：里面是限流区、`fg_noquery` 日志格式和凭据查询串的 map，现网站点不引用它们，不受影响；唯一对现网生效的是 http 层的 `error_log ... crit`（现网站点没有自己的 error_log，之后也只写 crit 级别，不再写带查询串的逐请求错误行）。所以**切站前排查 502**（上游断开、超时）时，nginx 的 error.log 里看不到原因，现网访问日志也没有上游状态和耗时：看 new-api 容器的日志（`sudo docker logs --since 10m <new-api 容器>`）。

- `gen-env.sh` 的参数是业主本人的邮箱，写进 `ADMIN_EMAIL`，就是后台管理员的登录名（第一次启动时由 `AUTO_SETUP` 建号）。用业主能收信的真实邮箱，不用 bot 或测试邮箱；以后改要在后台里改，改 `.env` 不会改已有账号。
- 管理员初始密码写在 `.env` 的 `ADMIN_PASSWORD` 里（64 位十六进制），只有 root 可读。业主第 1 步登录后在后台改掉（下面“第 1 步”第 2 项），之前 root 能用它登录。
- `gen-env.sh` 同时生成固定的 `TOTP_ENCRYPTION_KEY`（64 位十六进制）。它必须一直不变：换了，所有用户的两步验证密钥都解不开。它随 `.env` 一起进加密备份（第 2 节），切换前按第 7 节检查。
- compose 里固定了：访问令牌 15 分钟（`JWT_ACCESS_TOKEN_EXPIRE_MINUTES=15`，不能是 0，0 会退回 24 小时）、刷新令牌 7 天（`JWT_REFRESH_TOKEN_EXPIRE_DAYS=7`）、余额预留用上游默认值（不设 `BILLING_MINIMUM_BALANCE_RESERVE`）。deploy-check 会检查这几项。
- 其余 nginx 文件（`deploy/sub2api-cutover/`，切站时用，PLAN §18 第 5 步）：`nginx/fluxgate-limits.conf` 已在上面放到 `/etc/nginx/conf.d/`；`fluxgate-static.conf`、`fluxgate-site-headers.conf`、`fluxgate-retired.conf`、`fluxgate-sub2api-proxy.conf`、`fluxgate-sub2api-rootapi.conf`、`fluxgate-no-cred-query.conf` 放到 `/etc/nginx/snippets/`；旧客户端提示页 `compat/desktop-upgrade.html` 放到 `/var/www/fluxgate/compat/desktop-upgrade.html`（0644，原样复制，nginx 的 CSP 固定了它里面样式的哈希）。生产用的是 443 的 `fluxgate-sub2api.conf`；18091 的 QA 前端只用于测试。
- 切换时停用 nginx 的默认站点：`sudo rm /etc/nginx/sites-enabled/default`（只删符号链接，`sites-available/default` 保留）。现网的默认站点（80 端口的 `default_server`）没有自己的 `access_log`，继承 `nginx.conf` http 层的 combined 格式（带查询串），error_log 也是 main 层的 `error` 级别；按 IP 或未知主机名来的请求会把查询串写进日志（2026-12-22 只读检查现网）。停用后 80 端口由 `fluxgate-sub2api.conf` 的 80 server 接（只做跳转），`nginx.conf` 不用改。
- 登录后台之前，业主本人要先接受合规承诺（PLAN §13）。

### 第 1 步：管理后台配置（PLAN §18 第 1 步，§14）

分工（coco 定，2026-12-22）：业主只做必须本人做的事，其余由 worker 通过管理 API 完成，结果由切换前检查（第 7 节）核对。任何一步都不直接写数据库。

顺序不能换：先接受承诺，再建密钥。0.2.31 里建密钥的接口在合规检查之后，没接受就建不了；`ops/admin-config.sh` 在任何写入之前先查承诺状态，没接受就停下（`ops/test/admin-config-test.sh` C1）。

上游代理（coco 2026-12-22 决定保留，PLAN §8）：新栈里的条目名为 `s-old-socks5`。它的地址、端口、用户名和密码不进仓库、聊天、邮件或报告，只用这个名字称呼。账号绝不改成直连：没有这个条目或探测失败时，脚本和本手册都停下报告。

业主本人（经管理隧道，OWNER-GUIDE A）：
1. 登录后台，接受合规承诺（PLAN §13）。worker 不代为接受；管理密钥技术上能调用接受接口，`ops/admin-config.sh` 从不调用它（deploy-check 和 C5 检查）。
2. 改管理员密码：`个人资料` → `修改密码`，新密码只由业主保存，不写在任何 bot 能读的地方。改之前，`.env` 里的初始密码（`ADMIN_PASSWORD`，root 可读）能以管理员身份登录；改了以后那一行只是失效的旧值（sub2api 只在没有管理员时用它建号，重启不会改回）。改密码会让已登录的会话失效，重新登录即可。
3. 在 `设置` → `安全与认证` → `管理员访问密钥` 创建一把密钥给 worker：名称 `step1-worker`，有效期为当前时间加 1 天，允许的 IP 留空（应用只听本机地址），勾选全权访问并确认。完整密钥只显示这一次。
4. 把密钥放到服务器上一个只有 root 可读的文件里，不经过聊天、邮件或别的文件。在自己的 SSH 会话里运行下面的命令，粘贴密钥后回车（输入不回显，不进 shell 历史）：
   ```sh
   sudo bash -c 'umask 077; IFS= read -rs k; printf "%s\n" "$k" > /root/fluxgate-step1.key'
   ```
   然后告诉 coco 已放好。
5. 代理条目（二选一，由业主批准的上线确认单决定）：确认单上有“worker 从 S-old 库复制代理凭据”这一行，就跳过这一项，由 worker 做第 7 项；没有这一行，业主在 `IP管理` 页面自己建一个条目：名称 `s-old-socks5`，协议 socks5，填入现用代理的地址、端口、用户名和密码，`到期回退` 选“不回退”（不选“回退直连”）。

worker（在主机上，只用 curl 和 jq，不编译）：
6. 倍率：`ops/owner-decisions.env` 的 `GROUP_RATE_MULTIPLIER` 是 0.3（PLAN §14 第 6 项、§19），部署目录里是评审过的提交的版本。业主以后在后台改了倍率，要同时提交一行改这个文件，否则 `check-models.sh` 失败。
7. **（有闸门）复制代理凭据：只有 coco 确认业主批准的上线确认单上有“worker 从 S-old 库复制代理凭据”这一行，才运行；在那之前谁都不读这份凭据，只读也不行。** `sudo bash ops/sold-proxy-copy.sh --sheet-approved`：在 S-old 的 postgres 容器里做一次 SELECT，把代理写进 `/root/fluxgate-proxy.json`（0600），不打印任何值。业主已在第 5 项建了条目时不运行。
8. `sudo bash ops/admin-config.sh plan` 核对，然后 `sudo bash ops/admin-config.sh apply`（第一遍）：设置 PLAN §14 的全部设置项（第 1–5、9、11、13、14、16 项；第 12 项在业主给了文字时用 `CONTACT_INFO='...'` 传入）、过载冷却（第 17 项）、分组（第 6 项，倍率取自 `owner-decisions.env`）、渠道和价卡（第 8 项），并准备代理条目 `s-old-socks5`（已有就照用，没有就从第 7 项的文件建，到期回退为“不回退”，建好后脚本立即删掉那个文件）。每遍 `apply` 都先经 `POST /api/v1/admin/proxies/:id/test` 对 `s-old-socks5` 探测一次，然后才做其他写入（只打印成功与否和耗时，不打印出口地址）；所以业主做 OAuth 之前就知道代理可用。**探测失败就停下报告，不把账号改成直连。** 这时还没有上游账号，脚本以退出码 3 停下，提示业主录入账号。分组 `default` 和「内测」不动。脚本每次请求都写进 `audit_logs`（`admin.api_key.request`），回滚保护能看到。

业主本人：
9. 录入上游账号：平台 anthropic，**先选代理 `s-old-socks5`，再做 OAuth 授权**（业主自己的 Anthropic 登录）。分组和模型白名单不用填。如果忘了选代理就做了授权，这次 OAuth 是直连出去的：停下，告诉 coco，不要继续，也不要自己补选代理；由 coco 决定怎么处理。

worker：
10. `sudo bash ops/admin-config.sh apply`（第二遍）：同样先探测一次（失败就停，不改直连）。账号的代理如果不是 `s-old-socks5`（没选或选了别的），脚本停下报告，不会默默补上，由 coco 决定。通过后把账号挂到这个分组、设好 9 个模型的白名单（第 7 项；响应里的凭据已脱敏，送回时 sub2api 保留原有密钥，凭据不经过脚本）。
    已知残留风险（上游行为，不打补丁）：0.2.31 做 OAuth 换令牌时，如果读代理记录出错，会按没有代理继续（`oauth_service.go:156-161`、`313-318`）。概率很低；脚本和切换前检查看不到这种一次性的直连。
11. `sudo bash ops/check-models.sh`。除了“已撤销密钥”一项，其余都应是 ok（包括每个启用的上游账号都用 `s-old-socks5`）。

收尾（当天）：
12. 业主在同一页面把 `step1-worker` 永久撤销；worker 删除两个文件：`sudo rm -f /root/fluxgate-step1.key /root/fluxgate-proxy.json`。
13. 核对两个文件都不在：`sudo ls -l /root/fluxgate-step1.key /root/fluxgate-proxy.json` 应对两个都报 `No such file or directory`。再跑一次 `sudo bash ops/check-models.sh`，应输出 `check-models OK`（第 7 项检查没有未撤销的管理密钥：过期或停用但没撤销的也算失败）。之后按第 7 节做其余切换前检查。

第 10 项 Google 登录是可选的：要开的话，业主在 Google 控制台登记回调，在后台自己填 client secret（凭据由业主本人录入）。

## 2. 备份与异机副本

- 服务器上每天由 cron 执行，也可以手动执行：`sudo bash ops/backup.sh manual`。
- 产物在 `BACKUP_DIR`（默认 `/var/backups/fluxgate-sub2api`），都已用公钥加密：
  - `sub2api-<UTC>-<label>.db.dump.gpg`（用只读角色 `sub2api_backup` 导出，不用超级用户）
  - `.appdata.tgz.gpg`
  - `.env.gpg`：整个 `.env`，包括 `TOTP_ENCRYPTION_KEY` 和 `JWT_SECRET`；没有它，恢复后两步验证无法解密
  - `.counts`
  - `MANIFEST`

  保留 `BACKUP_KEEP_DAYS` 天，至少留最新 3 份。
- 让工作站能拉取（服务器上做一次）。拉取用专用账号 `fluxgate-pull`：没有 sudo，只能 SFTP，只在 `fluxgate-backup` 组里：
  ```sh
  sudo groupadd -f fluxgate-backup
  sudo useradd -m -s /usr/sbin/nologin -G fluxgate-backup fluxgate-pull     # 不加进 sudo 组
  sudo install -d -m 0700 -o fluxgate-pull -g fluxgate-pull /home/fluxgate-pull/.ssh
  # 把工作站新生成的公钥（见下）写进 /home/fluxgate-pull/.ssh/authorized_keys（0600，属主 fluxgate-pull）
  # chroot 目录本身属主 root、组和其他人不可写（sshd 的要求）；备份文件在里面对组可读
  sudo install -d -m 0755 -o root -g root /var/backups
  sudo install -d -m 0750 -o root -g fluxgate-backup /var/backups/fluxgate-sub2api
  sudo tee /etc/ssh/sshd_config.d/60-fluxgate-pull.conf >/dev/null <<'CONF'
  Match User fluxgate-pull
      ChrootDirectory /var/backups/fluxgate-sub2api
      ForceCommand internal-sftp -R
      DisableForwarding yes
      AllowTcpForwarding no
      X11Forwarding no
      PermitTTY no
  CONF
  sudo sshd -t && sudo systemctl reload ssh
  # 在 .env 里设 BACKUP_PULL_GROUP=fluxgate-backup
  ```
  之后的加密文件、`.counts` 和 MANIFEST 权限为 0640，属组是这个组。账号被关在 `/var/backups/fluxgate-sub2api` 里，只读 SFTP，所以在它看来备份目录就是 `/`，拉取时要设 `PULL_SRC=/`（安全复核 S7）。检查：`sudo -l -U fluxgate-pull` 显示不能运行 sudo；用这个账号 `ssh` 登录得不到 shell；SFTP 里上传、建目录、删除都被拒绝，看不到 `/etc`。
  - **备份 0640 的前提**（安全复核接受 0640 root:`fluxgate-backup` 代替 0600 的两个条件，缺一个就不设 `BACKUP_PULL_GROUP`，备份保持 0600 root）：`fluxgate-backup` 组里只有专用拉取账号 `fluxgate-pull`，没有任何人或服务账号（检查：`getent group fluxgate-backup` 的成员只有 `fluxgate-pull`）；这个账号只能读备份目录，靠上面的 Match 块（强制 `internal-sftp -R`、chroot、没有 shell）。`.env` 始终是 0600 root。
  - **启用前必须先通过**：隔离栈上用同一个 Match 块的测试（`F:\fluxgate-build-tmp\sub2api-fresh\bin\qa-s7-chroot.sh`，记录在 `reports\s7-chroot.txt`）：chroot 内 `internal-sftp -R` 能拉取并且哈希一致，写入全部被拒。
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
  PULL_SRC=/ bash /f/workbench/<仓库>/deploy/sub2api/ops/pull-backups.sh fluxgate-backup-pull /f/fluxgate-backups/sub2api
  ```
  - 只拉 MANIFEST 里列出、且名字符合固定格式的文件（不接受 `/` 和 `..`），每个文件（包括 `.counts`）都按 MANIFEST 核对 sha256（安全复核 S7）。读不到 MANIFEST 或文件列表、有被拒或校验失败的文件时，退出码非零。脚本只处理密文，不碰私钥，也从不删除本地文件。日志写在 `pull.log`。
  - 负面测试（不连网，替身服务器）：`bash ops/test/pull-backups-test.sh`，应显示 `pass=10 fail=0`。启用定时任务之前先跑一次。
  - 用 Windows 计划任务每天运行一次（不弹窗）：
    ```bat
    schtasks /Create /TN fluxgate-sub2api-pull /SC DAILY /ST 13:00 /TR "\"C:\Program Files\Git\bin\bash.exe\" -lc 'PULL_SRC=/ bash /f/workbench/<仓库>/deploy/sub2api/ops/pull-backups.sh'"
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
- 同一次演练里检查 `.env` 备份能解开、里面的变量齐全（只打印变量名和个数，不打印值）：
  ```sh
  gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --pinentry-mode loopback -d $B/$X.env.gpg | bash /f/workbench/<仓库>/deploy/sub2api/ops/env-check.sh
  ```
  应显示 `env backup OK`；缺少某个密钥或 `TOTP_ENCRYPTION_KEY` 不是 64 位十六进制时为 `FAILED`。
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
5. 如果主机本身也丢了（`.env` 不在了）：先在新主机上按第 1 节放好文件，然后在工作站解密 `.env.gpg`，经 SSH 管道直接写成 `/opt/fluxgate-sub2api/.env`（`sudo install -m 0600 /dev/stdin .env`），不在工作站落明文；必须用备份里的 `TOTP_ENCRYPTION_KEY` 和 `JWT_SECRET`，不能重新生成。
6. `sudo docker compose start sub2api`，再核对行数：`sudo docker compose exec -T postgres psql -U postgres -d sub2api -At -f - < ops/table-counts.sql`。
7. 恢复之后，上一次升级的快照不再对应当前库：`rollback.sh` 的完整回滚会拒绝（第 6 节）。要换回旧镜像用 `--image-only`。

## 5. 升级（一条命令）

```sh
sudo bash ops/upgrade.sh weishaw/sub2api:<版本>@sha256:<index digest>
```

- 第一步必定是加密备份；然后在本机生成快照 `sub2api_pre_<UTC>`，换镜像，等待健康。
- 停应用之后任何一步失败都会告警，并停在确定的状态（QA 第 3 轮第 2 项，`ops/test/upgrade-test.sh` 4 个场景）：
  - 换镜像之前失败（停应用、快照、写记录）：新版本从没运行过，数据库没动，旧版本重新启动；
  - 换镜像之后失败（改 `.env`、启动、180 秒内不健康）：自动执行 `rollback.sh --accept-older-snapshot`，镜像和数据库一起回去。快照是几秒前停着应用时拍的，比它新的内容只可能来自失败的新版本，所以这里不需要“快照比配置旧”的保护。
- 记录写在 `upgrade-history.log`。
- 升级前要先在隔离栈用恢复出的库跑一遍同一条命令（PLAN §2）。
- **每次升级之后重跑控制台 CSP 检查**（nginx 的第二条 CSP 拦下所有第三方脚本，PLAN §15）：先在隔离栈、再在生产跑 `compat-check.sh`（断言第二条 CSP 在、里面没有 airwallex、sub2api 的 nonce CSP 也在）；再用浏览器登录一个普通用户，打开控制台各页面（仪表盘、API 密钥、用量、模型广场、可用渠道、个人资料，以及充值、订阅、订单页），开发者工具里只应看到 Airwallex 那两个脚本被拒，没有白屏、没有一直加载的页面。新版本多了别的被拒脚本时，先在隔离栈判断它是不是页面必需的，再决定改 CSP 还是暂缓升级。
- **开启在线支付或验证码之前，先改 CSP**：在 `fluxgate-sub2api.conf` 的 `location /` 那条第二 CSP 里加上支付或验证码的域名（`script-src`、`frame-src`、`connect-src`），在隔离栈验证后再在后台开启。顺序反过来，支付页会被浏览器拦下。

## 6. 回滚（一条命令）

```sh
sudo bash ops/rollback.sh              # 镜像和数据库一起回到升级前
sudo bash ops/rollback.sh --image-only # 只换镜像（升级没有跑迁移时）
```

- 失败的库改名为 `sub2api_failed_<UTC>` 保留，升级后写入的数据只在这个库里。
- 连续两次回滚会被拒绝。
- **完整回滚在两种情况下会被拒绝，拒绝时不做任何改动**（QA 演练 D2，QA 报告 RUNBOOK-PR50-71c0eb3）：
  - 快照比库里最近一次**管理员发起的修改**旧。时间取自 `audit_logs`（`ops/admin-change-time.sql`）：管理后台下成功的 POST、PUT、PATCH、DELETE，拒绝信息里会写出是哪个请求。打开管理页面时控制台自动发出的只读 POST（统计、邮件模板预览等，清单在 SQL 里）不算，所以升级后只是查看后台不会挡住回滚。应用自己写的设置不算（例如 `claude_code_client_version_synced`、`openai_codex_client_version_synced`、启动默认值、ops 运行时默认值、通知邮件的发送状态、备份记录，清单见该 SQL 文件开头），所以版本号自动同步不会挡住回滚。**直接改库（绕过后台）不会留下审计记录，这个保护看不到**；
  - 当前的 `sub2api` 库不是升级时拍快照的那个库：升级记录里的 `db_oid=` 和当前库的 oid 不同（第 4 节的真恢复会新建一个库，oid 就变了），或者升级记录早于 `db_oid=`。这时回到快照会丢掉恢复后的数据。
  
  被拒绝时先做一次备份（`sudo bash ops/backup.sh manual`），再决定：
  - `sudo bash ops/rollback.sh --image-only`：只换镜像，保留当前库；
  - `sudo bash ops/rollback.sh --accept-older-snapshot`：确实要回到快照，快照之后的修改会丢失（仍保留在 `sub2api_failed_<UTC>` 里）。
  
  测试：`ops/test/rollback-guard-test.sh`（存根 6 个场景，加一个真 PostgreSQL 上的 SQL 检查）。
- **用户自己写入的数据不会挡住回滚**（安全复核 4600c35）：升级之后的注册、新建的 key、兑换、扣费和用量都不是管理员操作，保护看不到它们，完整回滚会把它们丢掉（只留在 `sub2api_failed_<UTC>` 里）。回滚之前先比较快照和当前库的行数，变了的表（例如 users、api_keys、usage_logs、redeem_codes、payment_orders）就是会丢的数据；有的话优先 `--image-only`：
  ```sh
  for d in sub2api_pre_<UTC> sub2api; do sudo docker compose exec -T postgres psql -U postgres -d $d -At -f - < ops/table-counts.sql > /tmp/counts.$d; done
  diff /tmp/counts.sub2api_pre_<UTC> /tmp/counts.sub2api
  ```
  **行数相同不代表没有变化**（安全复核 58f99bf）：改密码、停用 key、兑换码状态变化、余额变化都是原地修改，不改变行数。行数只能发现新增和删除；要确认没有原地修改，按时间查升级时间之后的行：users、api_keys、payment_orders 看 `updated_at`，redeem_codes 没有 `updated_at`，看 `used_at`（兑换时间）。
- **不要用管理后台自带的 S3 恢复**（安全复核 4600c35）：它在同一个数据库里重建表（oid 不变），连 `audit_logs` 也被覆盖，回滚保护既看不出库被换过，也看不到之前的管理员操作；用过之后完整回滚就不再安全。恢复一律按第 4 节做。
- 快照不存在时也在停应用之前退出，不做任何改动。
- 快照和 failed 库确认不再需要后，由人工删除（需要业主确认）：
  ```sh
  sudo docker compose exec -T postgres psql -U postgres -c "drop database <name>"
  ```

## 7. 切换前检查（生产，只读）

| 底线 | 命令 | 期望 |
| --- | --- | --- |
| 1 | 外部，**必须从不在 22 端口 allow-list 里的来源**运行（例如手机热点；从 allow-list 来源扫会看到 22 开着，证明不了限源）：`nmap -Pn -p- <公网IPv4>`；主机有 IPv6 时再扫一次：`nmap -6 -Pn -p- <公网IPv6>`；主机：`sudo ss -lntp`；云控制台导出安全组规则（IPv4 和 IPv6 两套） | IPv4 和 IPv6 都只开放 80、443（22 对这个来源不通）；18090 和 18092 只在 127.0.0.1；没有 5432 和 6379（安全复核 S6） |
| 1（22 限源） | 从**不在** allow-list 的来源（例如手机热点）：`nc -vz -w 5 <公网IPv4> 22`；主机有 IPv6 时再测 `nc -6 -vz -w 5 <公网IPv6> 22` | 超时或拒绝；从 allow-list 来源能连上（安全复核 S6） |
| 2 | `curl -sI http://fluxgate.tech/`；`echo \| openssl s_client -connect fluxgate.tech:443 -servername fluxgate.tech 2>/dev/null \| openssl x509 -noout -dates -subject` | 301 到 https；证书在有效期内 |
| 2（证书校验） | 不加 `-k`：`curl -sS -o /dev/null -w '%{http_code} %{ssl_verify_result}\n' https://fluxgate.tech/`，对 `https://sub2api.fluxgate.tech/` 再做一次 | `200 0` 和 `403 0`：证书链和主机名都校验通过（S6） |
| 3 | `curl -s -o /dev/null -w '%{http_code}' https://fluxgate.tech/api/v1/admin/users`；`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/api/v1/auth/login -H 'content-type: application/json' -d '{}'` | 404；400（登录接口正常） |
| 3（管理域名） | 从外部：`for p in / /login /admin/users /api/v1/admin/users /api/v1/auth/login /health; do curl -s -o /dev/null -w "%{http_code} $p\n" https://sub2api.fluxgate.tech$p; done` | 全部 403（安全复核 S1）。管理员只通过 SSH 隧道 `ssh -N -L 18092:127.0.0.1:18092 fluxgate` 访问 `http://127.0.0.1:18092/`（只听本机的 nginx 入口，带第二条 CSP）。主机上：`curl -sI http://127.0.0.1:18092/login` 有两条 `Content-Security-Policy`（nginx 的一条不含 airwallex），`sudo ss -lntp` 里 18092 只在 127.0.0.1 |
| 4 | 弱口令：`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/api/v1/auth/login -H 'content-type: application/json' -d '{"email":"<ADMIN_EMAIL>","password":"admin123"}'`；安装向导：`curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/setup/install`；管理员口令长度：`sudo awk -F= '/^ADMIN_PASSWORD=/{print length($2)}' .env` | 401；404；64（gen-env 生成的 64 位十六进制，S6） |
| 4–7、10 | `sudo docker compose config --images`；`sudo stat -c '%a %U' .env`；`sudo docker compose exec -T postgres psql -U postgres -Atc "select rolsuper from pg_roles where rolname='sub2api'"` | 都带 digest；`600 root`；`f` |
| 7（nginx canary） | `c=canary-$(date +%s)`；`curl -s -o /dev/null "https://fluxgate.tech/v1/models?key=$c"`；`curl -s -o /dev/null "http://fluxgate.tech/?key=$c"`；然后在主机上 `sudo grep -rc "$c" /var/log/nginx/` | 每个日志文件计数都是 0（查询串不进日志，80 端口也一样，S2/S6） |
| 8 | 服务器 `.env` 里的 `BACKUP_GPG_FPR` 是业主密钥的指纹；工作站 `pull.log` 里有最新一份；按第 3 节演练一次 | 指纹一致；拉取成功；行数全部一致 |
| 8（无私钥） | 全盘查找，不只默认的 `~/.gnupg`（私钥可能放在别的 `GNUPGHOME` 下）：`sudo find / -xdev \( -path /proc -o -path /sys -o -path /var/lib/docker/overlay2 -o -path /var/lib/containerd \) -prune -o \( -path '*/private-keys-v1.d/*' -type f -print \) -o \( -name secring.gpg -size +0 -print \) 2>/dev/null`；有其他挂载的文件系统（`findmnt -t ext4,xfs,btrfs`）时对每个挂载点再跑一次 | 没有输出（安全复核 S4）。`ops/backup.sh` 每次的自动检查只覆盖各账号默认的 `~/.gnupg` |
| 8（拉取账号） | `sudo -l -U fluxgate-pull`；`ssh fluxgate-backup-pull true`；`echo 'put /etc/hostname /x' \| sftp -b - fluxgate-backup-pull`；`echo 'ls /etc' \| sftp -b - fluxgate-backup-pull` | 不能运行 sudo；没有 shell（只允许 SFTP）；上传被拒（Permission denied）；`/etc` 不存在（被 chroot 在备份目录里，S7） |
| 8（备份角色和 .env） | `sudo docker compose exec -T postgres psql -U postgres -Atc "select rolname, rolsuper from pg_roles where rolname in ('sub2api','sub2api_backup')"`；`ls /var/backups/fluxgate-sub2api/*.env.gpg \| tail -1` | 两行都是 `f`；有最新一份 `.env.gpg`（第 3 节演练里用 `env-check.sh` 检查过） |
| 并发上限 | `sudo docker compose exec -T postgres psql -U sub2api_backup -d sub2api -Atc "select key, value from settings where key = 'default_concurrency' or key like 'auth_source_default_%_concurrency' order by key"` | 正好 8 行，每一行都是 `3`：`default_concurrency` 加上 7 个注册来源（dingtalk、email、github、google、linuxdo、oidc、wechat，0.2.31 的全部来源）。上游默认是 5（PLAN §12，coco 定 3）。少行或不是 3 就在后台改（没启用的来源也要改），改完再查一次 |
| 两步验证（首发关闭） | `sudo docker compose exec -T postgres psql -U sub2api_backup -d sub2api -Atc "select key, value from settings where key in ('totp_enabled','step_up_enabled') order by key"` | `step_up_enabled\|false` 和 `totp_enabled\|false`（没有这两行也算，上游默认都是关闭；PLAN §14 第 16 项）。`TOTP_ENCRYPTION_KEY` 仍按下一行检查 |
| 应用设置 | `sudo docker compose exec -T sub2api env \| grep -E '^(JWT_ACCESS_TOKEN_EXPIRE_MINUTES\|JWT_REFRESH_TOKEN_EXPIRE_DAYS\|BILLING_MINIMUM_BALANCE_RESERVE)='`；`sudo awk -F= '/^TOTP_ENCRYPTION_KEY=/{print length($2)}' .env` | `15`、`7`，没有 `BILLING_MINIMUM_BALANCE_RESERVE`；`64`（只打印长度）。TOTP 密钥是启动条件 |
| 模型和价格 | `sudo bash ops/check-models.sh` | `check-models OK`：每个启用的上游账号和渠道的模型白名单正好是 `ops/priced-models.txt` 的 9 个；模型广场里这 9 个都有输入和输出价格，没有别的模型（不售的 4 个都不在）；分组 `fluxgate-anthropic` 的描述为空（gateway 启动条件）；分组倍率等于 `ops/owner-decisions.env` 里的 `GROUP_RATE_MULTIPLIER`（0.3；是 `PENDING_OWNER` 或无效值就失败，PLAN §14 第 6 项）；过载冷却是开启、1 分钟（PLAN §14 第 17 项）；没有仍可用的管理密钥（第 1 节第 1 步的密钥已撤销或过期，也没有旧式 `admin_api_key`）；每个启用的上游账号都用代理条目 `s-old-socks5`（启用、到期不回退） |
| 日志不含凭据 | `sudo nginx -T 2>/dev/null \| grep -n error_log`；`sudo nginx -T 2>/dev/null \| grep -n access_log`；`ls /etc/nginx/sites-enabled/`；`sudo docker compose exec -T postgres psql -U postgres -Atc 'show log_statement' -c 'show log_parameter_max_length_on_error'` | `error_log` 只有两种行：每个 server 和 http 层的 `crit`，以及 `nginx.conf` main 层那一行（启动日志，可以是 `error`）。http 层如果多出一条不带 `crit` 的 `error_log`，默认 server 的请求仍会把查询串写进 error.log（安全复核实测），有就先删掉再切换。`access_log` 除了 `nginx.conf` http 层那一行（没有 server 继承它），其余都是 `fg_noquery`；`sites-enabled` 里没有 `default`（第 1 节）。`none` 和 `0`。应用日志用默认级别 info，不记录请求体和 Authorization（QA 7.5 两次导出没有发现） |
| 云盘加密（只读） | 云控制台查看系统盘和数据盘的“加密”属性，以及自动快照的加密属性 | 都已加密。没加密时记到 PLAN §19 由 coco 决定，不在切换前自己改 |
| 旧客户端和 URL | 在主机上：`NGINX_LOGS_CMD='sudo cat /var/log/nginx/access.log /var/log/nginx/error.log' sh tools/deploy-check/compat-check.sh https://fluxgate.tech`（必须设 `NGINX_LOGS_CMD`，否则日志检查会被跳过，输出里不能有 `skip log check`） | `compat-check OK`：`/oauth/desktop/authorize` 是静态升级页（一个 CSP、no-store、无跳转、哈希一致），`/api/v1/desktop/token` 401，`/pricing` 404，跳转是相对地址，凭据放在 API 查询串里返回 400，所有金丝雀不进日志 |
| 下载（切换当天，桌面安装包放好后） | `curl -s -o /dev/null -w '%{http_code}\n' https://fluxgate.tech/download/<安装包文件名>`；`curl -s https://fluxgate.tech/download/SHA256SUMS.txt`；`curl -s https://fluxgate.tech/download/<安装包文件名> \| sha256sum` | 200；200；算出的哈希和 SHA256SUMS.txt 里这个文件的一行一致（web 测试 2026-12-22：隔离栈上还是 404，因为安装包在切换当天才放） |
| 流式（切换当天，真实上游） | 用测试 key 请求一段长回复，经 nginx：`curl -N -sS -o /tmp/stream.txt -w 'ttfb=%{time_starttransfer} total=%{time_total}\n' https://fluxgate.tech/v1/messages -H "x-api-key: $KEY" -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' -d '{"model":"claude-haiku-4-5-20251001","max_tokens":1500,"stream":true,"messages":[{"role":"user","content":"Count from 1 to 300, one number per line."}]}'`；再用 `curl -N ... \| while IFS= read -r l; do date +%s.%N; done \| awk 'NR==1{a=$1} {b=$1} END{print "first",a,"last",b}'` 记录第一块和最后一块到达的时间 | 首字节时间远小于总时间，各块陆续到达，不是最后一次性到达（`proxy_buffering off`）；记录 ttfb 和 total |
| 真实上游（切换当天，PLAN §18 第 3 步，阻塞上线） | 用专用测试用户的 key（PLAN §11，切换当天创建），经 nginx（`https://fluxgate.tech/v1`）：① 9 个模型各 1 次流式、1 次非流式 `/v1/messages`，共 18 次，每次 `max_tokens` 小于 20；② 1 次 Sonnet 4.5 超过 200k 输入的请求；③ claude-sonnet-5 在 `/v1/chat/completions` 上 1 次非流式、1 次长的流式（`curl -N` 记首字节和总时间）；在后台“使用记录”里逐行核对模型、usage、`total_cost`、`actual_cost` | ① 18 次都是 200，`total_cost` = 官方价 × 用量，`actual_cost` = `total_cost` × 分组倍率；② 被拒绝（预期，不算失败）；③ Chat Completions 格式（choices、message 或 delta、finish_reason、usage，流以 `data: [DONE]` 结束），各块陆续到达，计费用 Sonnet 5 价卡。用完把测试 key 停用（不删除）。**失败时**：不切流量（已切的按 PLAN §6 回维护页）；记录失败的调用、状态码和返回内容（不记 key）；先查渠道映射、账号白名单、上游额度和价卡。某个模型修不好，就从渠道和账号白名单里去掉它，重跑 `check-models.sh` 和这一行，经业主同意后再上线；不改价格，不跳过 ③（操练场依赖它） |
| 站点 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech https://sub2api.fluxgate.tech` | 全部 ok（包括 `/`、各页面、`/site/` 的 CSP 和 nosniff；管理域名的行默认都期望 403） |

## 8. 监控和告警

- cron 每 5 分钟运行一次 `ops/monitor.sh`，状态变化时通过 `ops/alert.sh` 发 webhook。
  - webhook 是 release bot 的 Orca webhook，URL 只写在 `.env` 的 `ALERT_WEBHOOK_URL` 里。
  - 发送的 JSON 为 `{"host","check","state","time","text"}`，内容不含任何密钥。
- `monitor.sh` 还检查 Redis（带密码 `PING`，失败告警 `redis=...`），以及 nginx 限流：error_log 是 crit 之后，limit_req 的拒绝不再写进 error.log，改为数访问日志里新增的 429 行，每次运行达到 `RATE_LIMIT_ALERT`（默认 100）就告警 `nginx-429>=...`。
- 每天 01:05 UTC（北京时间 09:05）`ops/negative-balance.sh` 把余额为负的用户（只有用户 id、余额、并发数和状态，不含邮箱）发到 webhook；没有就不发。
- 手动测试：`sudo bash ops/alert.sh manual TEST "test from fluxgate"`。
- 查看日志：
  - `journalctl -t fluxgate-sub2api-monitor`
  - `journalctl -t fluxgate-sub2api-backup`
  - `sudo docker compose logs --since 1h sub2api`

### 负余额告警的处理

透支是设计允许的（PLAN §12）：最多约 3 个大请求同时在途（并发 3），加上最长 300 秒的鉴权缓存延迟。对告警里列出的每个用户：

1. 在后台把这个用户停用，或把并发改成 1（`用户` → 编辑）。
2. 通过 release bot 告诉业主（用户 id、余额），由业主和用户结算。
3. 结算后重新启用，或把并发改回 3。

不删除任何用户数据。

### 强制用户下线（应急）

访问令牌有效期 15 分钟。退出登录和“撤销全部会话”只作废刷新令牌，已经发出的访问令牌在到期前仍然有效。要立刻让某个用户下线：在后台停用这个用户，或改他的密码或邮箱；之后最多 15 分钟内旧访问令牌全部失效。

### 没有 error.log 细节时怎么排查

nginx 的 error_log 是 crit（QA 7.5），按请求的错误不再写进 error.log，因为那一行会带上完整的查询串。排查时看访问日志 `/var/log/nginx/access.log`（仍然不记录查询串）：

- `$status`、`us=`（上游状态）、`ua=`（上游地址）、`rt=` 和 `urt=`（总耗时和上游耗时）、`rl=`（请求长度）、`rid=`（请求 id）。
- 413 是请求体超过 100 MB（这时 `us=` 是 `-`，没有转给上游）；504 是上游超时；502 时用 `rid=` 去应用日志里找：找不到、`urt=` 接近 0，是 nginx 连不上 sub2api（看 `docker compose ps`）；找得到，是 sub2api 自己返回的 502（多半是上游模型服务出错）。
- `rid=` 也作为 `X-Request-ID` 传给 sub2api，应用日志里的 `request_id` 是同一个值：`sudo docker compose exec -T sub2api grep <rid> /app/data/logs/sub2api.log`。
- 还会进 error.log 的只有 crit 及以上的按请求消息（例如打开的文件太多、磁盘写满、静态目录里出现非普通文件），这些说明主机本身有问题，也会带上请求行（已知残留，PLAN §17）。

## 9. 隔离 QA 栈（WSL `fg-cutover95`，只用于测试）

| 项目 | 位置 |
| --- | --- |
| 栈目录 | `/root/fluxgate-sub2api`（`.env` 0600） |
| 备份 | `/root/fluxgate-sub2api-backups`（只用于测试的密钥对，私钥在 `F:\fluxgate-build-tmp\sub2api-fresh\qa-keys\`，与生产无关） |
| 直连 | `http://127.0.0.1:18090` |
| QA 前端 | `http://127.0.0.1:18091`，用 `qa/front.conf` 和生产的 `fluxgate-static.conf`、`fluxgate-site-headers.conf`，站点是 main 的构建 |
| 生产 nginx 配置演练 | `fg-qa-prodnginx`（host 网络，自签证书，在 443/80 上跑本分支的 `fluxgate-sub2api.conf` 和 `pool.hardened.conf`）。用 `--resolve fluxgate.tech:443:127.0.0.1 -k` 访问；管理隧道入口在 `http://127.0.0.1:18092`。**和 PR 唯一有意的差别**：这里的 `fluxgate.conf` 和 `pool.conf` 去掉了 `limit_req zone=fg_login` 那一行（QA 的登录都来自 127.0.0.1），其余文件逐字节相同（PLAN §5） |
| QA 账号和只读库 | `F:\fluxgate-build-tmp\sub2api-fresh\qa-access\qa-access.env`（只有当前用户可读） |

- 重建生产 nginx 演练（`bin/qa-prod-nginx-<commit>.sh`）会先把旧日志复制到 `/root/qa-prodnginx-logs/<UTC>/` 再重建，不再丢日志；只换配置或站点时用 `bin/qa-prodnginx-reload-<commit>.sh`，原地复制后 `nginx -s reload`，不重启容器。
- QA 栈不连接任何生产数据、凭据或上游。
- 升级、回滚和恢复演练的命令与生产相同。

## 10. 切换当天：从切站到新客户端可下载

目标：官网切到新站之后，新客户端尽快可以下载，中间的空档越短越好。安装包、`SHA256SUMS.txt` 和 `latest.json` 都提前准备，发布只是一次移动。

0. **两种安装包和首次运行的门槛**（coco 决定，2026-12-22）。PR 37 在安全复核通过增量（冻结在 19ad676）后合并；**合并不等于发布**。两个包都由 release 从合并后的同一个 PR 37 提交用 `package-win` 构建：

   | 包 | 构建类型 | 站点 | 什么时候验证什么 |
   | --- | --- | --- | --- |
   | A. 候选包 | `FLUXGATE_BUILD_KIND=qa` | 可以用 `FLUXGATE_SITE_ORIGIN` 指向隔离栈 | 切换前，在隔离栈上：启动、粘贴 key、模型目录、对话、美元余额；B1–B3 修复后没有重做的隔离栈实测；在旧版上覆盖安装（数据保留，要求重新连接） |
   | B. 正式包 | `FLUXGATE_BUILD_KIND=release`（默认） | 写死为 `https://fluxgate.tech`，忽略 `FLUXGATE_SITE_ORIGIN` | 发布前只做三项不启动的检查（第 1 步末尾）；切换后在生产栈上粘贴 key 并完成一次对话（第 6 步）；记录发布的大小和 SHA256 |

   - **门槛（两个包任何一个第一次运行之前都要满足）**：事故报告第 8 节第 1–6 项已满足；有安全复核的证据；已经通过 coco 取得业主同意。三项缺一项就不运行。
   - 签名：**不签名，和以前一样**（coco 决定，2026-12-22）。Windows SmartScreen 会提示警告，这一条列在上线确认单上。因为没有签名，服务器上的文件和发布记录里的 SHA256 一致是唯一的完整性依据（第 3 步末尾的断言）。
   - macOS 包不在这次上线范围内（PLAN §16）。

1. **提前（切换前一天或更早）**：把桌面给的三个文件放到主机的暂存目录，和发布目录在同一个文件系统上，这样发布时的 `mv` 是原子的：
   ```sh
   sudo install -d -m 0755 -o root -g root /var/www/fluxgate/download /var/www/fluxgate/downloads/fluxgate-agent
   sudo install -d -m 0750 -o root -g www-data /var/www/fluxgate/.staging-download
   # 复制 <安装包>.exe、SHA256SUMS.txt、latest.json 到 .staging-download/，然后：
   cd /var/www/fluxgate/.staging-download && sha256sum -c SHA256SUMS.txt && jq -e . latest.json >/dev/null && echo staged-ok
   sudo chmod 0644 /var/www/fluxgate/.staging-download/*
   ```
   目录属主 root，文件 0644，nginx（www-data）只读。`.staging-download` 不在任何 nginx location 里（以点开头，静态规则不匹配），外部访问不到。

   **正式包发布前的三项检查**（在构建机上对打包出的 resources 目录做，不启动应用；前两项的步骤见 PR 37 的 `docs/RELEASE.md`）。三项都通过，安装包才能进入第 3 步发布：
   ```sh
   node tools/build-kind.mjs <resources>          # 必须输出 "build kind: release"
   cd apps/backend && FLUXGATE_RELEASE_PACKAGE=<resources> node --test test/site-origin.test.mjs
   (cd "$(mktemp -d)" && npx --yes @electron/asar@4.3.4 extract-file <resources 的绝对路径>/app.asar package.json && node -p "require('./package.json').version")   # 必须输出 0.6.6
   ```
   第二项把 `FLUXGATE_SITE_ORIGIN` 设成别的地址，用假 key 连接；只要有请求的目标不是 `https://fluxgate.tech` 就失败。请求在进程内拦截，什么都不会发出去。

   第三项是版本核对（coco 决定发布版本为 **0.6.6**）：只读取包内 `resources/app.asar` 里的 `package.json`（命令在 `mktemp -d` 建的空目录里执行，因为 `extract-file` 把文件写到当前目录，不能在源码目录里跑；`@electron/asar` 固定为 4.3.4，resources 用绝对路径），版本必须正好是 `0.6.6`；安装包文件名必须和它一致：正式包 `Fluxgate-Setup-0.6.6-x64.exe`，候选包 `Fluxgate-Setup-0.6.6-qa-<short>-x64.exe`。版本或文件名不一致就不发布。也可以用其他只读方式读取 asar 里的 `package.json`，结果必须相同。

   核对构建提交包含快速对话的修复 d1f0164（PLAN §17 G4 桌面那一条依赖它），在 fluxgate_agent 仓库里：
   ```sh
   git fetch origin && git merge-base --is-ancestor d1f0164 <构建提交> && echo contains-d1f0164
   ```
   没有输出 `contains-d1f0164`（退出码 1）时，把 PLAN §17 G4 桌面那一条删掉的最后一句加回给用户的说明里，并写进发布记录。

   记录这次构建：合并后的提交、`package-win` 运行的 URL、安装包文件名、包内版本（第三项检查的输出）、大小和 SHA256。结果连同上面 d1f0164 的核对结果一起写进发布记录。发布记录放在 `F:\fluxgate-build-tmp\sub2api-fresh\release\desktop-release-record.md`（草稿已在），并写进 PR 37 或发布说明；**不放在服务器的下载目录里**（放在那里，文件和记录可能一起被改，记录就失去了核对的意义）。
2. **切站**（PLAN §18 第 7 步）：确认官网和 `/v1` 正常（RUNBOOK §7 的站点和流式检查）。
3. **发布**（紧接着做，一次移动）：
   ```sh
   cd /var/www/fluxgate/.staging-download
   sudo mv <安装包>.exe SHA256SUMS.txt /var/www/fluxgate/download/
   sudo mv latest.json /var/www/fluxgate/download/latest.json   # 最后放：旧客户端看到它才会去下载
   ```
   如果桌面要求 `/downloads/fluxgate-agent/` 也有一份，按同样顺序放到那里。

   **断言（安装包不签名，这是唯一的完整性检查）**：在服务器上对放好的文件计算 SHA256，和第 1 步发布记录里的 SHA256 比较；发布记录里的就是通过了三项不启动检查的那个文件。不一致就按第 8 步撤回，不继续：
   ```sh
   sha256sum /var/www/fluxgate/download/<安装包>.exe     # 必须等于发布记录里的 SHA256
   stat -c %s /var/www/fluxgate/download/<安装包>.exe     # 必须等于发布记录里的大小
   ```
   如果发布了 `latest.json`：它里面已有的大小和 sha256 也必须和发布记录一致（只核对已有字段，不新增字段）。
4. **检查**：
   ```sh
   sh tools/deploy-check/download-check.sh https://fluxgate.tech
   sh tools/deploy-check/compat-check.sh https://fluxgate.tech
   ```
   应全部 ok：
   - `latest.json` 为 200、`application/json`、合法 JSON（没发布时是 404）；`SHA256SUMS.txt` 为 200；
   - 列出的每个安装包：200，没有跳转，`Content-Length` 等于实际字节数，类型不是 `text/html`，哈希一致，Range 请求返回 206（桌面 switch-day-client.md 第 5 节）；
   - `/downloads/fluxgate-agent/tools/tool-versions.json`：**404**（nginx 自己的 404 页，不是官网页面）。首发不提供应用内的 Git 和 ffmpeg 下载（coco 决定，2026-12-22，PLAN §16），`REQUIRE_TOOLS` 保持关闭。再确认主机上没有工具清单，也没有工具程序：`sudo find /var/www/fluxgate/downloads/fluxgate-agent \( -name tool-versions.json -o -path '*/tools/*' \) -print` 没有输出；
   - 缺文件返回 404；`/oauth/desktop/authorize` 是升级页，`/api/v1/desktop/token` 返回 401。
5. **桌面的切换当天检查**（桌面 switch-day-client.md 第 5 节）：

   | 检查 | 预期结果 |
   | --- | --- |
   | 打开官网首页，看下载区 | 显示新版版本号，按钮指向新安装包 |
   | `curl -sI <安装包地址>` | 200，不是重定向，`Content-Length` 等于发布记录里的大小，类型不是 `text/html` |
   | 下载安装包后算 SHA256 | 与发布记录一致 |
   | `curl -s -o /dev/null -w '%{http_code}' https://fluxgate.tech/downloads/fluxgate-agent/tools/tool-versions.json` | 404（首发不提供工具下载，coco 决定；不是官网页面） |
   | 主机上 `sudo find /var/www/fluxgate/downloads/fluxgate-agent \( -name tool-versions.json -o -path '*/tools/*' \) -print` | 没有输出：没有工具清单，也没有 Git、ffmpeg 等工具程序 |
   | `curl -s https://fluxgate.tech/download/latest.json`（只有决定启用自动更新才需要） | 200，是 JSON；再按桌面的 `feed.mjs verify` 验证，预期 `sees: available` |
   | `curl -s -o /dev/null -w '%{http_code}' -X POST https://fluxgate.tech/api/v1/desktop/token` | 401 |
   | 用 0.6.3 r3 点“检查更新” | 显示“检查更新失败”，这是正常的 |
   | 用 0.6.6 正式包点“检查更新” | 提示未启用自动更新，并有“打开官网”按钮 |
   | 新版首次启动，粘贴 key | 连接成功，能看到模型列表和美元余额，能完成一次对话 |
   | 在装有旧版数据的测试机上覆盖安装 | 要求重新连接；旧工作台会话不显示，数据文件仍在 |

6. **正式安装包（kind=release）**，安装包发布之后、标记切换完成之前。忽略站点覆盖变量的检查已在发布前做过（第 1 步末尾），这里只在生产上检查一次：

   | 检查 | 预期结果 |
   | --- | --- |
   | 在已切换的生产栈上，用正式包粘贴 key 连接一次，再完成一次对话 | 连接成功，对话完成 |
   | 官网上发布的安装包大小和 SHA256 | 与第 1 步记录的构建一致 |

7. **业主操作（切换当天，安装包发布之后）**——旧版登录页的样子和“打开下载页”的效果只有源码和原功能的证据，没有实测（PLAN §17 已知风险；QA 1.7 改为“业主切换当天本人验证”）：
   1. 切换完成后，打开自己电脑上现有的 Fluxgate（旧版）。
   2. 如果显示未登录或弹出「会话已失效」，点「Log in」或「重新登录」。如果仍显示已登录，先在账户菜单里退出登录，再点登录。说明：旧版要等原登录令牌到期、去刷新时才发现服务已切换，所以切换后一段时间内可能仍显示已登录；切换后在旧版里退出登录是否顺利未经实测。
   3. 登录窗口里应出现「旧版已停止服务，请安装新版」页面。点「打开下载页」，系统浏览器应打开官网下载区。
   4. **安装前确认（负责人：coco；没有 coco 的确认，业主不开始安装）**。依据 `F:\fluxgate-tmp\sub2api-client\owner-install-note.md`（桌面 bot 整理，coco 批准，2026-12-22） 第一节：
      - coco 通知各 bot 停掉从 `F:\fluxgate-build-tmp`、`F:\fluxgate-qa-tools`、`F:\fluxgate-security-work`、`F:\fluxgate-tmp`、`F:\fluxgate-web-out` 启动的程序，并自己再查一遍确实没有从这些路径启动的进程。原因：安装程序把路径以安装目录 `F:\fluxgate` 开头的进程都当成 Fluxgate，会提示「正在运行」，点确定会结束它们（读安装脚本得出，没有实际触发过）。
      - coco 查看 C 盘剩余空间，不足 5 GB 就先清理。原因：即使装在 F 盘，安装的临时文件也在 C 盘；安装程序先删旧版再解压新版，空间不足时可能旧版已删、新版没装上。估计峰值约 1.4 GB，这个数和门槛都未验证。
      - 要提醒业主的三点（详见下一项的说明）：这次安装不需要管理员权限；只需要备份 `%APPDATA%\FluxgateAgent` 这一个文件夹；安装会清空 `F:\fluxgate`。
      - coco 确认后告诉业主可以开始。
   5. **业主安装正式版 0.6.6**：下载新版，覆盖安装，打开后按提示用 API 密钥连接一次。旧版的本机工作台会话在新版里不显示，数据仍保留在电脑上。给业主的说明如下，原样取自同一份文件第二节（OWNER-GUIDE C 也有一份）；0.6.6 的安装程序还没有运行过，标「未验证」的地方都没有实测，未验证的清单在说明后面：

      **安装前**

      - 在 Fluxgate 里选「退出」；右下角托盘里如果有 Fluxgate 图标，也要退出。
      - 把 `%APPDATA%\FluxgateAgent` 整个文件夹复制一份到别处（在资源管理器地址栏输入 `%APPDATA%` 回车就能找到）。您的数据目录在默认位置，只需要复制这一个文件夹。
      - 安装会清空 `F:\fluxgate` 这个文件夹。里面如果放过自己的文件，请先移走。
      - 这次安装不需要管理员权限。安装包没有签名，Windows 可能提示「Windows 已保护你的电脑」（未验证是否会出现）。

      **安装**

      - 安装包文件名是 `Fluxgate-Setup-0.6.6-x64.exe`，SHA256：`0847a28768e674fd4113c7f2d20ae1523a38681854161750255b832797ebb531`。文件名或 SHA256 对不上就不要运行，告诉我们。
      - 核对方法：在安装包所在的文件夹里打开 PowerShell，运行 `Get-FileHash .\Fluxgate-Setup-0.6.6-x64.exe`，把结果里的 Hash 和上面的值比对（不分大小写）。安装包没有签名，这个值是您在本机唯一的完整性检查。
      - 如果 Windows 提示「Windows 已保护你的电脑」，要在 SHA256 对上之后才点「更多信息」再点「仍要运行」。
      - 运行 0.6.6 安装包，安装目录保持原来的 `F:\fluxgate` 不改。
      - 安装程序会先自动卸载旧版，再装新版。您的数据文件夹不会被动。
      - 新版打开后，以前的会话不会显示（文件还在磁盘上），需要粘贴密钥重新连接。

      **装好之后（这四步就是验收）**

      1. 打开 Fluxgate。
      2. 粘贴您的密钥，点连接。
      3. 发一句话。
      4. 看到回复。

      四步都成了就算通过。任何一步不对，停在那里告诉我们，不用自己反复试。

      **出问题时发给我们什么**

      - 提示或界面的截图。
      - `%APPDATA%\FluxgateAgent\logs` 这个文件夹（压缩后发）。只发给 coco，不要发到群里或别处：我们没有逐项确认过日志里一定不含登录令牌或密钥。
      - 不要发密钥，截图里如果露出密钥请先遮住。

      **安装失败时**

      - 不要删除 `%APPDATA%\FluxgateAgent` 和您刚才复制的那一份。
      - 先确认 Fluxgate 已经退出，再重新运行同一个 0.6.6 安装包，安装目录仍选 `F:\fluxgate`。
      - 如果提示「Fluxgate 无法关闭」而 Fluxgate 明明已经退出，多半是 C 盘空间不够，请告诉我们，先不要反复重试。

      **还是不行**

      - 在 Windows 设置的「应用」里卸载 Fluxgate，重启电脑，再装一次。这时安装目录要自己重新选成 `F:\fluxgate`。卸载不会删除数据文件夹。
      - 仍然失败就停下，把提示截图发给我们。不要装回 0.6.3，它连不上新服务。

      哪些没有验证（同一份文件第三节，原样）：

      | 内容 | 状态 |
      |---|---|
      | 正式包启动、粘贴密钥连新服务收发消息 | 未实测。正式包从未启动过；同一提交的测试包 12 月 22 日不带密钥运行过一次，界面和本地后端正常。业主安装后的四步是第一次验收 |
      | 日志里不含登录令牌、刷新令牌、工作台密钥 | 未确认，没有做过逐项审查，所以日志只发给 coco |
      | 日志在 `%APPDATA%\FluxgateAgent\logs` | 读代码得出（main.ts:157），未在业主电脑上查看 |
      | 0.6.6 的安装、覆盖安装、卸载 | 未实测。同一套安装配置 12 月 9 日在这台电脑的测试目录里做过 0.6.3 的静默安装、覆盖安装和卸载，记录显示通过 |
      | 手动点界面安装、装在 `F:\fluxgate`、从 0.6.3 升到 0.6.6 | 未实测 |
      | 不需要管理员权限 | coco 只读查看：卸载登记只在当前用户下 |
      | 数据目录在默认位置 | coco 只读查看：`data-location.txt` 指向默认位置，`storage-config.json` 不存在 |
      | `F:\fluxgate` 里没有业主另放的文件 | coco 只看了顶层，没有往 `locales` 和 `resources` 里面看 |
      | 重新运行同一个安装包能装上 | 读安装脚本得出；0.6.6 未验证 |
      | 先卸载再装、卸载后要重新选目录 | 读安装脚本得出；0.6.6 未验证 |
      | 用复制的数据文件夹恢复数据 | 未验证 |
      | 重启电脑 | 一般做法，没有本项目的依据 |
      | 「无法关闭」实为空间不足 | 读安装脚本得出（复制失败用的是同一句提示），未验证 |

   6. **业主装完后**，coco 通知各 bot 恢复。

   如果第 3 项没出现提示页，或链接点了没反应：直接在浏览器打开 https://fluxgate.tech 下载新版（仍然先做第 4 项），并把当时看到的画面告诉 release。
8. **失败时**：把 `latest.json` 移回暂存目录（旧客户端就不会去下载），其余文件留着，修好后重新执行第 3、4 步。不删除任何文件。
9. 切换日 + 30 天（PLAN §16），两条临时规则一起删除，`nginx -t` 后 reload：
   - `fluxgate-sub2api.conf` 里 `location = /api/v1/desktop/token` 的 401；
   - `fluxgate-sub2api.conf` 里 `location = /oauth/desktop/authorize` 的静态升级页（`/var/www/fluxgate/compat/desktop-upgrade.html` 可以留着，不再被引用）。

   删除之后，这两个地址回到 `^~ /api/v1/desktop/` 的 503 和 `^~ /oauth/` 的 302 → `/login`；同时把 `tools/deploy-check/cutover-urls.tsv` 和 `compat-check.sh` 里对应的行改掉。
