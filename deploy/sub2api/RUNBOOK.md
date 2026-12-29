# sub2api 运维手册

所有命令在生产主机上以 root 执行，目录为 `/opt/fluxgate-sub2api`（即本目录的副本）。方案和理由见 [PLAN.md](PLAN.md)。生产主机只有 2 核、3.8 GB，没有 swap，不在上面构建，只拉取固定的镜像。

## 1. 首次安装

**未取得所有者明确切换确认，自第 0 步起禁止对正式服务器操作，不删数据、不停旧服务。**（PLAN §18）

```sh
sudo install -d -m 0750 /opt/fluxgate-sub2api
# 从仓库复制 compose.yml .env.example initdb/ ops/ pricing/ 到 /opt/fluxgate-sub2api/（pricing/ 是 Opus 5.6、Sonnet 5.6、Sonnet 5 的官方价文件，PLAN §11）
cd /opt/fluxgate-sub2api
sudo sh ops/gen-env.sh <业主的管理员邮箱>      # 写 .env（0600，随机密钥，不打印）；邮箱写进 ADMIN_EMAIL
sudo vi .env                                  # 填 BACKUP_GPG_FPR、UPSTREAM_HOSTS、STATUS_FILE（第 8 节），有 webhook 的话填 ALERT_WEBHOOK_URL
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
- 其余 nginx 文件（`deploy/sub2api-cutover/`，切站时用，PLAN §18 第 5 步）：`nginx/fluxgate-limits.conf` 已在上面放到 `/etc/nginx/conf.d/`；`fluxgate-static.conf`、`fluxgate-site-headers.conf`、`fluxgate-retired.conf`、`fluxgate-sub2api-proxy.conf`、`fluxgate-sub2api-rootapi.conf`、`fluxgate-no-cred-query.conf` 放到 `/etc/nginx/snippets/`；旧客户端停用提示页 `compat/desktop-upgrade.html` 放到 `/var/www/fluxgate/compat/desktop-upgrade.html`（0644，原样复制，nginx 的 CSP 固定了它里面样式的哈希）。生产用的是 443 的 `fluxgate-sub2api.conf`；18091 的 QA 前端只用于测试。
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
10. `sudo bash ops/admin-config.sh apply`（第二遍）：同样先探测一次（失败就停，不改直连）。账号的代理如果不是 `s-old-socks5`（没选或选了别的），脚本停下报告，不会默默补上，由 coco 决定。通过后把账号挂到这个分组、设好 11 个模型的白名单（第 7 项；响应里的凭据已脱敏，送回时 sub2api 保留原有密钥，凭据不经过脚本）。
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
- 工作站（这台 Windows）每天 13:00（本机时间）拉取一次，存到 `F:\fluxgate-backups\sub2api\`。实际的设置（2026-12-26）：
  - 计划任务 `fluxgate-sub2api-pull` 运行 `wscript.exe //B //Nologo F:\fluxgate-backups\bin\pull-hidden.vbs`，它不开窗口地运行同一目录的 `pull.cmd`，后者设 `PULL_SRC=/` 并用 Git Bash 运行同一目录的 `pull-backups.sh`。到点时电脑关着，开机后补跑。
  - `bin` 里的 `pull-backups.sh` 是本仓库 `ops/pull-backups.sh` 的副本：仓库里改了，要再复制一次。
  - 手动运行一次：`schtasks /Run /TN fluxgate-sub2api-pull`，然后看 `F:\fluxgate-backups\sub2api\pull.log` 的最后一行，应是 `failed=0`，`newest=` 是最新一份备份。
  - 服务器上的监控在 72 小时没有看到这个账号登录时告警（第 8 节）。它只看登录，不看文件是否拉全，所以每次演练前也看一眼 `pull.log`。
  - 只拉 MANIFEST 里列出、且名字符合固定格式的文件（不接受 `/` 和 `..`），每个文件（包括 `.counts`）都按 MANIFEST 核对 sha256（安全复核 S7）。读不到 MANIFEST 或文件列表、有被拒或校验失败的文件时，退出码非零。脚本只处理密文，不碰私钥，也从不删除本地文件。日志写在 `pull.log`。
  - 负面测试（不连网，替身服务器）：`bash ops/test/pull-backups-test.sh`，应显示 `pass=10 fail=0`。启用定时任务之前先跑一次。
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
| 并发上限 | `sudo docker compose exec -T postgres psql -U sub2api_backup -d sub2api -Atc "select key, value from settings where key = 'default_concurrency' or key like 'auth_source_default_%_concurrency' order by key"` | 正好 8 行，每一行都是 `5`：`default_concurrency` 加上 7 个注册来源（dingtalk、email、github、google、linuxdo、oidc、wechat，0.2.31 的全部来源）。和上游默认相同（PLAN §12，业主 2026-12-29 从 3 改成 5）。少行或不是 5 就在后台改（没启用的来源也要改），改完再查一次 |
| 两步验证（首发关闭） | `sudo docker compose exec -T postgres psql -U sub2api_backup -d sub2api -Atc "select key, value from settings where key in ('totp_enabled','step_up_enabled') order by key"` | `step_up_enabled\|false` 和 `totp_enabled\|false`（没有这两行也算，上游默认都是关闭；PLAN §14 第 16 项）。`TOTP_ENCRYPTION_KEY` 仍按下一行检查 |
| 应用设置 | `sudo docker compose exec -T sub2api env \| grep -E '^(JWT_ACCESS_TOKEN_EXPIRE_MINUTES\|JWT_REFRESH_TOKEN_EXPIRE_DAYS\|BILLING_MINIMUM_BALANCE_RESERVE)='`；`sudo awk -F= '/^TOTP_ENCRYPTION_KEY=/{print length($2)}' .env` | `15`、`7`，没有 `BILLING_MINIMUM_BALANCE_RESERVE`；`64`（只打印长度）。TOTP 密钥是启动条件 |
| 模型和价格 | `sudo bash ops/check-models.sh` | `check-models OK`：每个启用的上游账号和渠道的模型白名单正好是 `ops/priced-models.txt` 的 11 个（切换当天按真实上游一行去掉了 Opus 5.6、Sonnet 5.6 或 Fable 5.2 时是剩下的）；模型广场里这些模型都有输入和输出价格，没有别的模型（不售的 4 个都不在）；分组 `fluxgate-anthropic` 的描述为空（gateway 启动条件）；分组倍率等于 `ops/owner-decisions.env` 里的 `GROUP_RATE_MULTIPLIER`（0.3；是 `PENDING_OWNER` 或无效值就失败，PLAN §14 第 6 项）；过载冷却是开启、1 分钟（PLAN §14 第 17 项）；没有仍可用的管理密钥（第 1 节第 1 步的密钥已撤销或过期，也没有旧式 `admin_api_key`）；每个启用的上游账号都用代理条目 `s-old-socks5`（启用、到期不回退） |
| 日志不含凭据 | `sudo nginx -T 2>/dev/null \| grep -n error_log`；`sudo nginx -T 2>/dev/null \| grep -n access_log`；`ls /etc/nginx/sites-enabled/`；`sudo docker compose exec -T postgres psql -U postgres -Atc 'show log_statement' -c 'show log_parameter_max_length_on_error'` | `error_log` 只有两种行：每个 server 和 http 层的 `crit`，以及 `nginx.conf` main 层那一行（启动日志，可以是 `error`）。http 层如果多出一条不带 `crit` 的 `error_log`，默认 server 的请求仍会把查询串写进 error.log（安全复核实测），有就先删掉再切换。`access_log` 除了 `nginx.conf` http 层那一行（没有 server 继承它），其余都是 `fg_noquery`；`sites-enabled` 里没有 `default`（第 1 节）。`none` 和 `0`。应用日志用默认级别 info，不记录请求体和 Authorization（QA 7.5 两次导出没有发现） |
| 云盘加密（只读） | 云控制台查看系统盘和数据盘的“加密”属性，以及自动快照的加密属性 | 都已加密。没加密时记到 PLAN §19 由 coco 决定，不在切换前自己改 |
| 旧客户端和 URL | 在主机上：`NGINX_LOGS_CMD='sudo cat /var/log/nginx/access.log /var/log/nginx/error.log' sh tools/deploy-check/compat-check.sh https://fluxgate.tech`（必须设 `NGINX_LOGS_CMD`，否则日志检查会被跳过，输出里不能有 `skip log check`） | `compat-check OK`：`/oauth/desktop/authorize` 是静态停用提示页「此版本已停用」（一个 CSP、no-store、无跳转、哈希一致），`/api/v1/desktop/token` 401，`/pricing` 404，跳转是相对地址，凭据放在 API 查询串里返回 400，所有金丝雀不进日志 |
| 旧下载地址关闭（切换当天，QA 9.5） | `sh tools/deploy-check/download-check.sh https://fluxgate.tech` | `download-check OK: old downloads closed, …`；没发布新客户端时以 `no client published` 结尾：`/download/` 下任何路径（安装包，包括旧版本；`SHA256SUMS.txt`；`latest.json`）和 `/downloads/` 都是 nginx 自己的 404；首页、模型、文档、操练场页面及其加载的 `/site/` 资源里没有下载链接（见 §10 第 3 步） |
| 流式（切换当天，真实上游） | 用真的 Claude Code 和测试 key，经 nginx：设好 `ANTHROPIC_BASE_URL=https://fluxgate.tech` 和 `ANTHROPIC_AUTH_TOKEN` 后运行 `claude -p "Count from 1 to 300, one number per line." --model claude-haiku-4-5-20251001 --setting-sources local --output-format stream-json --include-partial-messages --verbose \| grep --line-buffered '"text_delta"' \| while IFS= read -r l; do date +%s.%N; done \| awk 'NR==1{a=$1} {b=$1} END{print "first",a,"last",b,"lines",NR}'` | 第一段和最后一段回复文字的到达时间明显相差几秒以上；几乎同时到达说明响应被缓冲了，不通过（`proxy_buffering off`）；记录两个时间和行数 |
| 只接受 Claude Code（切换当天） | `bash tools/deploy-check/client-check.sh https://fluxgate.tech`（不带 key，不会到达模型）；再用测试 key 各发 1 次：`curl` 直接请求 `/v1/messages`、`curl` 请求 `/v1/chat/completions` | `client-check OK`；两次 `curl` 分别是 503（`this group only allows Claude Code clients`）和 403，使用记录里没有这两次请求 |
| 真实上游（切换当天，PLAN §18 第 3 步，阻塞上线） | 用专用测试用户的 key（PLAN §11，切换当天创建），经 nginx（设 `ANTHROPIC_BASE_URL=https://fluxgate.tech`，不带 `/v1`，和 `ANTHROPIC_AUTH_TOKEN`）：① `ops/priced-models.txt` 的 11 个模型各用真的 Claude Code 发 1 次：`claude -p "Reply with ok" --model <模型> --setting-sources local`，共 11 次。分组只接受 Claude Code（业主 2026-12-24），所以不用脚本直接请求接口，也不为测试另开一个不限制的分组：OAuth 账号上的其他请求会被 sub2api 改写成 Claude Code 的样子，这正是业主要避免的。非流式、`/v1/chat/completions`、`reasoning_effort`和 `"speed": "fast"` 原来都靠脚本直接请求，现在会被分组拒绝，所以不再单独测；在后台“使用记录”里逐行核对模型、usage、`total_cost`、`actual_cost` | ① 11 次都有正常回复，`total_cost` = 官方价 × 用量（含缓存），`actual_cost` = `total_cost` × 分组倍率。用完把测试 key 停用（不删除）。**失败时**：不切流量（已切的按 PLAN §6 回维护页）；记录失败的调用、状态码和返回内容（不记 key）；先查渠道映射、账号白名单、上游额度和价卡。其他模型里某个修不好，就从渠道和账号白名单里去掉它，重跑 `check-models.sh` 和这一行，经业主同意后再上线；不改价格。**Opus 5.6 或 Sonnet 5.6 失败**（coco 决定，2026-12-23）：这个模型留在白名单外，其余模型照常上线，不阻塞切换。做法：从服务器上的 `ops/priced-models.txt` 删掉它那一行，`sudo bash ops/admin-config.sh plan` 再 `apply`（渠道、账号白名单和分组价卡随之去掉它），重跑 `check-models.sh`（少一个模型）和这一行；报告 coco（失败的调用、状态码和返回内容，不记 key），由 coco 告诉业主；之后在仓库补一个提交，同时改 `ops/priced-models.txt` 和 `tools/deploy-check/check.sh`（check.sh 断言正好 11 个模型，要改成剩下的个数，否则 deploy-check 失败）；官方价文件和它的 sha256 不用改（不在白名单的模型只是有价格，不开放路由，`check-models.sh` 打印一行 skip 跳过它） |
| 站点 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech https://sub2api.fluxgate.tech` | 全部 ok（包括 `/`、各页面、`/site/` 的 CSP 和 nosniff；管理域名 2026-12-28 起对外开放，它的行按表里写的核对；关回去以后用 `ADMIN_MODE=denied`，全部期望 403） |

## 8. 监控和告警

- cron 每 5 分钟运行一次 `ops/monitor.sh`。故障出现、变化、恢复时通过 `ops/alert.sh` 告警；故障持续时约每 6 小时重复一次；没发出去的，下一次运行重试。告警也写进 syslog（`journalctl -t fluxgate-sub2api`）。
- 告警有两条路，至少要开一条：
  - **站外检查**：`.env` 里设 `STATUS_FILE=/var/www/fluxgate/status.json`，监控每次运行都写 `{"state":"ok"|"problem","time":"<UTC>"}`，没有别的内容（这个文件是公开的）。最后一次发现故障后的 30 分钟内一直写 `problem`，这样很短的故障也会被看到。GitHub Actions 的 `uptime`（`.github/workflows/uptime.yml`）约每 10 分钟从外面看 `/health` 和 `/status.json`：打不开、状态是 `problem`、或时间超过 20 分钟，就运行失败，由 GitHub 发邮件。失败的步骤分两种：`Report that the site is down`（打不开，或状态读不到、不是最新的）和 `Report a problem on the server`（能打开，状态是 `problem`）。同一个故障 3 小时内只失败一次，中间的运行是绿色的，但有一步叫 `Outage already reported` 或 `Problem already reported`。已经报过 `problem` 之后站点又打不开，会马上再报。恢复时不发邮件。
  - **webhook**：地址只写在 `.env` 的 `ALERT_WEBHOOK_URL` 里。发送的 JSON 为 `{"host","check","state","time","text"}`，不含任何密钥。
  - 两个都空着时，`alert.sh` 返回失败。只开站外检查时，监控以外的告警（余额为负、升级失败）只进 syslog。
- 站外检查第一次启用的顺序：装好 nginx 的 `fluxgate-static.conf` 并 reload → 设 `STATUS_FILE`，运行一次 `monitor.sh` → `curl -si https://fluxgate.tech/status.json` 应是 200、`Cache-Control: no-store` 和上面的 JSON → 才合并工作流 → 在 Actions 页手动运行一次 `uptime`，应该是绿色，步骤 `Site is healthy` 运行过。监控在前 30 分钟内发现过故障的话，先修好，等状态变回 `ok`。
  - GitHub 把定时工作流的失败邮件发给最后改动它的 cron 行的人，这个人的 `Settings` → `Notifications` → `Actions` 要开着邮件。
  - 公开仓库 60 天没有任何提交，GitHub 会停掉定时工作流：到 Actions 页重新启用。
  - GitHub 的定时可能晚几分钟到几十分钟，它不是秒级的监控。

### 收到告警先做什么

先看那次运行里失败的是哪一步，再看 `Look at the site` 一步的输出，再到服务器上看是哪一项：`journalctl -t fluxgate-sub2api-monitor -n 20`（最后一行 `monitor:` 后面就是下面的文字，百分比、小时数、容器状态、HTTP 状态码等在它上面几行）。如果已经是 `monitor: ok`，故障在 30 分钟内出现过又恢复了：往前多看几次运行（`--since "1 hour ago"`）。整个站点打不开、SSH 也连不上，去云控制台看主机。

| 文字 | 意思 | 先做什么 |
| --- | --- | --- |
| `fg-sub2api: not healthy`、`fg-sub2api-postgres: not healthy`、`fg-sub2api-redis: not healthy`、`redis: no answer` | 容器没在运行或不健康；Redis 不应答 | `sudo docker compose ps`，再看 `sudo docker compose logs --since 30m <服务>` |
| `local-health: failed` | 应用在本机不应答 | 同上，看 `sub2api` |
| `public-health: failed`，而 `local-health` 正常 | nginx、证书或域名有问题 | `sudo nginx -t`、`systemctl status nginx` |
| `disk ...>=85%` | 磁盘快满 | `df -h`、`sudo du -xh --max-depth=2 /var \| sort -h \| tail`；不删备份 |
| `no backup in ...`、`newest backup older than 26 h` | 夜间备份没有成功 | `journalctl -t fluxgate-sub2api-backup -n 50`，修好后 `sudo bash ops/backup.sh manual` |
| `nginx-429>=...-per-run` | 一次运行间隔内限流拒绝太多（`RATE_LIMIT_ALERT`，默认 100） | 看访问日志里是哪些地址和路径 |
| `messages-5xx>=...-per-run` | `/v1/messages` 有很多 5xx（`MESSAGES_5XX_ALERT` 默认 20 个，并且至少占 `MESSAGES_5XX_SHARE` 默认 20%） | 下面“没有 error.log 细节时怎么排查”；同时有 `upstream:` 的告警就先处理那个 |
| `upstream: a group has no usable account` | 某个启用的分组里，账号全部停用、出错、关了调度或已过期 | 第 12 节 |
| `upstream: an account is in status error` | 有账号被标为错误，多半是授权失效 | 第 12 节“账号” |
| `upstream: every account of a group is limited or paused` | 某个分组的可用账号都在限流、过载或临时停用，而且 5 分钟后还不会恢复 | 第 12 节“上限” |
| `upstream: the proxy of an account is missing, off or expired` | 使用中的账号没有代理，或它的代理已删、停用、过期 | 第 12 节“代理” |
| `upstream: check failed` | 查询数据库失败，不知道上游状态 | 先看 postgres 容器；它正常就手动运行 `ops/upstream-state.sql`（命令见 `monitor.sh`） |
| `certificate ends within 21 days` | 证书没有按时续期（正常在到期前约 30 天续） | `sudo certbot renew --dry-run`、`systemctl list-timers \| grep certbot`；续好后 `sudo systemctl reload nginx` |
| `certificate: check failed` | 读不到站点的证书 | 同 `public-health` |
| `no off-site copy fetched for 72 h` | 工作站 72 小时没有来拉备份 | 工作站开着吗；第 2 节“手动运行一次”，看 `pull.log` |
| `off-site copy: check failed` | 读不到 sshd 的日志 | `journalctl -n 5`、`df -h` |

不用的分组请在后台停用，否则没有可用账号时会一直告警。

- 每天 01:05 UTC（北京时间 09:05）`ops/negative-balance.sh` 把余额为负的用户（只有用户 id、余额、并发数和状态，不含邮箱）发到 webhook；没有就不发。
- 手动测试：`sudo bash ops/alert.sh manual TEST "test from fluxgate"`。
- 查看日志：
  - `journalctl -t fluxgate-sub2api-monitor`
  - `journalctl -t fluxgate-sub2api-backup`
  - `sudo docker compose logs --since 1h sub2api`

### 负余额告警的处理

透支是设计允许的（PLAN §12）：最多约 5 个大请求同时在途（并发 5），加上最长 300 秒的鉴权缓存延迟。对告警里列出的每个用户：

1. 在后台把这个用户停用，或把并发改成 1（`用户` → 编辑）。
2. 通过 release bot 告诉业主（用户 id、余额），由业主和用户结算。
3. 结算后重新启用，或把并发改回 5。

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

## 10. 切换当天：旧客户端停用，业主网页验收

业主 2026-12-23 决定砍掉客户端项目：新系统不带客户端上线，官网不提供客户端下载，业主以后另做新客户端。**不发布 0.6.6**：安装包和 `SHA256SUMS.txt` 留在 F 盘原处，不删、不移、不上传到任何地方。**2026-12-24 更新**：业主要让用户下载新客户端。新客户端放在 `/client/`，用 `publish-client.sh` 单独发布（docs/SITE-DEPLOY.md「客户端下载」），可以在切换之后；没发布时官网不显示入口。下面关于 `/download/` 和旧客户端的要求不变。切换当天的阻塞项是 QA 清单的 9.1、9.4、9.5、9.6 和 1.7。

0. **切站前（PLAN §18 第 5 步，和其他 nginx 文件一起）**：
   - `fluxgate-static.conf` 里 `/download/`、`/downloads/` 一律 `return 404`（nginx 自己的 404），主机上 `/var/www/fluxgate/download/` 里现有的旧安装包和 `SHA256SUMS.txt` 留在原处，但再也不会被送出；新安装包不放上去。旧客户端的更新地址也被它挡住：0.6.3（r1–r3）没有内置更新源，从不请求；0.6.4、0.6.5 候选包构建时关闭了更新；文档里写的更新地址是 `https://fluxgate.tech/download/latest.json`，同样是 404（desktop 2026-12-23 答复，security 第 2 条）。用户在自己电脑上用环境变量指向别的更新源，不在服务器的控制范围内。
   - 旧客户端停用提示页 `compat/desktop-upgrade.html` 放到 `/var/www/fluxgate/compat/desktop-upgrade.html`（0644，原样复制；§7 末尾）。它只写「此版本已停用，请到 fluxgate.tech 网页注册并领取 key 使用」，没有脚本、没有令牌、没有 `fluxgate://`，不向任何人要密钥或令牌。旧客户端 0.6.3 点登录时在自己的登录窗口里打开 `/oauth/desktop/authorize`，看到的就是这一页；已登录的旧客户端刷新令牌时 `/api/v1/desktop/token` 返回 401，清掉会话后回到登录，同样看到这一页。旧客户端不经过任何更新源，这一页是服务器能让它显示提示的唯一位置。
   - 我们的服务器和 nginx 里没有任何把登录结果交给 `fluxgate://` 的页面或接口（旧的桌面登录在 new-api 里，切换后 new-api 停用；回调只接受 `http://127.0.0.1:<port>/callback`）。deploy-check 断言 nginx 配置和提示页里没有 `fluxgate://`（security 第 1 条）。
1. **切站**（PLAN §18 第 7 步）：确认官网和 `/v1` 正常（§7 的站点和流式检查）。
2. **9.1、9.4、9.6**：按 QA 清单在正式新栈上做（9.1 计费、9.4 nginx 标记复测、9.6 旧格式 key 返回干净的 401），流量切过去之前完成。
3. **9.5 旧下载地址关闭**（挡上线）：
   ```sh
   sh tools/deploy-check/download-check.sh https://fluxgate.tech
   sh tools/deploy-check/compat-check.sh https://fluxgate.tech
   curl -s -o /dev/null -w '%{http_code}\n' https://fluxgate.tech/download/latest.json   # 必须是 404
   ```
   三项都要满足：
   - 没发布新客户端时，新站没有客户端下载入口；任何时候，首页、模型、文档、操练场页面，以及它们加载的 `/site/` 资源里，没有指向 `/download`、`/downloads/`、`#download` 或 `.exe` 的链接（`download-check.sh` 第 2 部分）。官网由 web 修改，这里只检查。
   - `/download/` 不提供任何安装包，旧版本也不提供，不返回 `SHA256SUMS.txt`，不返回 `latest.json`：`/download/` 和 `/downloads/` 下的每个路径都是 nginx 自己的 404，不是官网或控制台页面，没有 `Content-Disposition`（`download-check.sh` 第 1 部分；旧客户端的更新地址 `/download/latest.json` 单独再查一次，见上面第三条命令）。
   - 全站爬一遍，没有失效的下载链接，首页、文档和页脚都没有（QA 用自己的爬虫做；`download-check.sh` 覆盖上面列出的页面）。
   - `compat-check OK`：`/oauth/desktop/authorize` 是静态停用提示页（字节和仓库里的一致），`/api/v1/desktop/token` 返回 401。
4. **1.7 业主验收（网页流程，挡上线）**：业主本人做，和 OWNER-GUIDE C 是同一份，和 QA 清单 1.7 的四步相同：

   用时：准备约 5 分钟，四步约 10 分钟。切站之后（RUNBOOK §10 第 2 步）由您本人做，**并且要等 QA 的 9.1 通过之后再做**：9.1 确认了正式新栈的分组确实能用上架的模型。QA 的 9.4、9.5、9.6 也要在这一天通过。全程不需要把密钥、密码或验证码发给任何人。

   **准备（不算在四步里）**

   - 电脑上要有 Claude Code：在 PowerShell 里运行 `claude --version`，能看到版本号就行。分组只接受 Claude Code（业主 2026-12-24 决定），操练场、curl 和其他软件都会被拒绝，不能用来验收。
   - 用一个普通用户账号，不用管理员账号（管理员账号只在 SSH 隧道里用）。还没有的话，先在 https://fluxgate.tech/register 注册一个，用您自己能收信的邮箱。
   - 新账号的余额是 0，发不了请求。按 A 节「生产新栈」的方法开隧道，打开 `http://127.0.0.1:18092/login` 用管理员登录，在 `用户管理` 里找到这个账号，点这一行的 `充值`，金额填 `1`（美元），备注写“业主验收”，确认。Claude Code 会随第一句话发送它自己的说明，所以一句“你好”的用量也有几万 token；1 美元一般够用，提示余额不足就再充 1 美元。

   **四步**

   1. **登录新站。** 浏览器打开 https://fluxgate.tech/login ，用这个普通账号登录。进去后左侧菜单有 `仪表盘`、`API 密钥`、`使用记录`。
   2. **领 key。** 左侧菜单 `API 密钥` → `创建密钥` → `名称` 填 `owner-check`，`分组` 只选 `fluxgate-anthropic`（下拉里可能还有 `default`、`内测` 等别的分组，都不要选）→ `创建`，然后在列表里这把密钥那一行复制完整密钥。
   3. **用 Claude Code 发一次请求。** 新开一个 PowerShell 窗口，把 `<你的key>` 整段（连同尖括号）换成刚复制的密钥，依次运行下面几行。含密钥的命令不要发给任何人，也不要截图。
      ```powershell
      $env:ANTHROPIC_BASE_URL = "https://fluxgate.tech"
      $env:ANTHROPIC_AUTH_TOKEN = "<你的key>"
      claude -p "你好" --model claude-sonnet-5 --setting-sources local
      ```
      最后的 `--setting-sources local` 让这一次不读您平时的 Claude Code 设置（例如 CC Switch 写进去的地址），否则请求可能发到别的地方。
      预期：一般一分钟内出现一段回复。出现错误提示时停下，把提示文字（不含密钥）告诉负责人。做完关掉这个窗口，设置就失效了，不影响您平时用的 Claude Code。
   4. **在用量页看到这次请求，扣费等于官方价 × 0.3。** 左侧菜单 `使用记录`（刷新一次）。最上面就是刚才的请求：`API 密钥` 是 `owner-check`，`模型` 是 `claude-sonnet-5`，端点是 `/v1/messages`。Claude Code 可能另外发一两个小请求，所以多出一两行是正常的。
      - 在这一行「费用」金额右边的 ⓘ 上悬停，弹出 `费用明细`：`倍率` 应是 `0.3x`，`用户扣费` 应等于 `原始` × 0.3。`原始` 是按官方价算出的金额，包括缓存创建和缓存读取的费用。

   四步都对就算通过。任何一步不对，停在那里，把画面截图（遮住密钥）告诉负责人，不要反复试。验收完在 `API 密钥` 页删除 `owner-check`：完整密钥会留在 PowerShell 的命令历史里，删除之前一直有效，删掉之后留下的值就失效了。

5. **失败时**：9.5 不通过时不标记切换完成。新客户端有问题时用 `publish-client.sh withdraw` 撤下，不影响网站。`/download/` 送出了文件，说明 nginx 不是本仓库的 `fluxgate-static.conf`，换回后 `nginx -t` 再 reload；页面里还有下载链接，交给 web 改，改完重跑第 3 步。1.7 不通过时按 OWNER-GUIDE C 的说明停下，告诉 coco。不删除任何文件。
6. 切换日 + 30 天（PLAN §16），两条临时规则一起删除，`nginx -t` 后 reload：
   - `fluxgate-sub2api.conf` 里 `location = /api/v1/desktop/token` 的 401；
   - `fluxgate-sub2api.conf` 里 `location = /oauth/desktop/authorize` 的静态停用提示页（`/var/www/fluxgate/compat/desktop-upgrade.html` 可以留着，不再被引用）。

   删除之后，这两个地址回到 `^~ /api/v1/desktop/` 的 503 和 `^~ /oauth/` 的 302 → `/login`；同时把 `tools/deploy-check/cutover-urls.tsv` 和 `compat-check.sh` 里对应的行改掉。`/download/` 和 `/downloads/` 的 404 不随之删除。

## 11. 上线后事项

不挡上线，上线后再处理：

| 事项 | 在哪里 | 为什么不在上线前做 |
| --- | --- | --- |
| 主机上的旧安装包和 `SHA256SUMS.txt` | `/var/www/fluxgate/download/`（以及 `/var/www/fluxgate/downloads/fluxgate-agent/`，如果有） | nginx 已经一律 404，文件不会被送出；按“不删数据”的规矩留在原处，是否移走或删除由业主决定 |
| `/download/`、`/downloads/` 的 404 规则 | `deploy/sub2api-cutover/nginx/fluxgate-static.conf` | 保留：它挡住旧客户端的更新地址，也让 9.5 可以检查；新客户端用 `/client/`，不改这条 |
| 旧客户端停用提示页和 `/api/v1/desktop/token` 的 401 | `fluxgate-sub2api.conf`、`compat/desktop-upgrade.html`、`qa/front-server.inc` | 旧客户端提示依赖它们，切换日 + 30 天按第 6 步删除 |
| `^~ /api/v1/desktop/` 的 503、`/api/v1/settings/public` 的旧桌面语义说明、GATE_DESKTOP | `fluxgate-sub2api.conf`、`deploy/sub2api-cutover/ROUTES.md` #18–#19、`scripts/cutover.sh` | 旧客户端的其他请求靠 503 停止；闸门和路由表的整理不影响上线 |
| 桌面相关的旧文档和契约测试 | `docs/DESKTOP-LOGIN.md`、`tools/contract-check/desktop-contract*.mjs`、`tools/desktop-login-e2e/`、`.github/workflows/new-api.yml` 的 Desktop 测试 | 只针对旧系统 new-api，不进入新系统的部署；删改要动 CI，留到上线后 |
| 官网上的客户端下载入口 | 官网（web）：`site/src/lib/links.ts`、`site/src/pages/home.tsx`、`site/src/pages/models.tsx`、`site/src/docs/zh.html`、`site/src/docs/en.html` | 旧入口已去掉。新入口只在 `/client/latest.json` 有效时显示（`site/src/lib/client.ts`） |

## 12. 上游账号、上限和代理出问题时

先分清是哪一种。开管理隧道（OWNER-GUIDE A），在 `账号管理` 看账号的状态，在 `IP管理` 对 `s-old-socks5` 点“测试连接”。**按这个顺序看：代理、账号、上限**，因为代理坏了，账号也会显示出错。

| 看到的 | 是哪一种 |
| --- | --- |
| 代理测试失败，或代理停用、过期 | 代理 |
| 代理正常，账号是错误状态，或提示需要重新授权 | 账号 |
| 账号正常，但显示限流或临时不可调度，带恢复时间 | 上限 |

**代理**

1. 向代理的提供方确认它是否在运行、是否到期。
2. 恢复了，或换了地址、端口、口令：业主本人在 `IP管理` 里改 `s-old-socks5` 这一条（名称不变，`到期回退` 仍选“不回退”），再点“测试连接”。这些值不进聊天、邮件或仓库。
3. 测试通过后，在 `账号管理` 对账号点“恢复状态”，再点“测试连接”。
4. **任何时候都不把账号改成直连**，也不点会让它直连的回退选项。没有可用的代理就保持停用，按下面“对用户”处理。

**账号**

1. 业主本人先用平常的方式登录上游网站，看账号是否正常、有没有通知邮件。
2. 账号正常、只是授权失效：代理测试通过后，业主本人在 `账号管理` 对它点“重新授权”（确认选的还是 `s-old-socks5`），然后“测试连接”。之后运行 `sudo bash ops/check-models.sh`。
3. 账号被停用或登不进去：不反复重试。按上游邮件里的办法申诉，由业主决定要不要换一个来源；按下面“对用户”处理。新账号的录入步骤是第 1 节第 9 到第 11 项。

**上限**

1. 看账号上显示的恢复时间。到点会自动恢复，不需要操作；没到上游真正的恢复时间就清除限流，只会马上再被拒绝。
2. 一小时内能恢复：等。更久：按下面“对用户”处理。
3. 经常碰到：看 `使用记录` 里谁用得多，由业主决定降低并发，或增加来源。

**对用户**（预计超过一小时）

1. 在后台 `公告` 发一条，只写事实和下次更新的时间，例如：“模型服务暂时不可用，我们正在处理，余额不受影响。下次更新：今天 18:00。”
2. 恢复之前不再给用户充值。
3. 恢复后：用 Claude Code 发一次请求（第 10 节第 4 步的方法），等监控输出 `monitor: ok`，再更新公告。
4. 超过一天没有恢复，由业主决定是否退款；退款只由业主本人做，先记下用户 id、金额和时间，再改余额。
