# sub2api 全新部署方案

状态：2026-12-22，方案和隔离 QA 栈已就绪，生产未动。官网和操练场从 main 560ff4b 构建。命令都在 [RUNBOOK.md](RUNBOOK.md)。

**结论**：在生产机上新建一个 sub2api 栈，用上游官方镜像，不改代码。不把 S-old 提升为唯一网关（理由见 §7）。老用户不导入（所有者 2026-12-22 决定，§10）：切换时旧 key 失效。用户重新注册并领取新 key；旧库加密备份保留 30 天，正余额核实后人工补发，测试账号不补。余额为负和售价已由 coco 决定，不再阻塞上线（§12；决定的归属见 §19）。所有管理后台操作都要等业主本人先在后台接受管理员合规承诺（§13，步骤见 [OWNER-GUIDE.md](OWNER-GUIDE.md)）。

## 1. 架构与配置

- 一个 Compose 项目 `fluxgate-sub2api`，包含 sub2api、PostgreSQL 和 Redis。nginx 用主机上现有的那一个。
- 镜像按 tag 和 digest 固定：
  - `weishaw/sub2api:0.2.31@sha256:056e4b8a…7f60`（revision eb78a337，等于上游标签 v0.2.31）
  - `postgres:17-alpine@sha256:84962f84…c5db325`
  - `redis:8-alpine@sha256:7c001f90…ddb2`
  - 对照基线是 0.2.26（`sha256:2fae951d…a8fa`，即上游 9494105）。
- 配置只放在 `compose.yml` 和 `.env.example` 两个文件里。
- 密钥放在主机的 `/opt/fluxgate-sub2api/.env`，权限 0600，属主 root。`ops/gen-env.sh` 生成 6 个各 32 字节的随机值，不打印出来。
- 端口只有 `127.0.0.1:18090`。PostgreSQL 和 Redis 不发布端口。
- 应用以非超级用户 `sub2api` 连库（`initdb/10-app-role.sh`）。Redis 密码从 stdin 传入，不出现在进程参数里。日志用 json-file，单个 20m，保留 5 个。

## 2. 上游不改

- **生产运行的版本**：上游镜像 `weishaw/sub2api:0.2.31`，按 digest 固定（revision eb78a337，即上游标签 v0.2.31），不在本地构建。
- **`src/sub2api` 不是生产版本**：main 上的 `src/sub2api` 是 0.2.26 的源码（上游 9494105，树 6f7ef172…，与上游完全一致），只作参考，不构建。
- 本文和其他文档里的源码行号都要写明出自哪个版本：“0.2.26 源码”指 `src/sub2api`，“0.2.31”指上游 v0.2.31 标签。
- 补丁清单：**无**。只用官方镜像。
- 如果将来必须打补丁：补丁以 `patches/NNNN-*.patch` 入库，基于对应的上游标签。用 `git am` 重放到新标签上，构建出的镜像按 digest 固定，替换 `SUB2API_IMAGE`，走同一套升级流程。
- 上游升级：逐个标签读发行说明、新增迁移和破坏性变更，然后在隔离栈上用恢复出的数据库跑一遍 `ops/upgrade.sh <tag@digest>`。全部通过后，再在生产执行同一条命令。

## 3. 升级与回滚（各一条命令）

- 升级：`sudo bash ops/upgrade.sh weishaw/sub2api:<版本>@sha256:<digest>`。
  - 不是 tag@digest 形式的引用会被拒绝。
  - 步骤依次为：拉取镜像 → **加密备份（必做的第一步）** → 停应用 → 用 `CREATE DATABASE … TEMPLATE` 在本机做快照 `sub2api_pre_<UTC>` → 写入 `upgrade-history.log` → 换镜像 → 启动 → 等待健康。180 秒内不健康就自动回滚。
- 回滚：`sudo bash ops/rollback.sh`。
  - 镜像恢复到上一版，数据库换回升级前的快照（上游没有 down migration）。
  - 失败的库改名为 `sub2api_failed_<UTC>` 保留，不删除。升级后写入的数据只存在于这个库里。
  - 只换镜像：`--image-only`。
  - 完整回滚在两种情况下拒绝、不做改动（RUNBOOK §6）：快照比最近一次管理员发起的修改旧（取自 `audit_logs`，应用自己写的设置如 `claude_code_client_version_synced` 不算；直接改库不在保护范围内）；或者当前库不是拍快照的那个库（升级记录的 `db_oid=` 与当前 oid 不同，例如 RUNBOOK §4 恢复之后）。确认要丢弃时用 `--accept-older-snapshot`。
- QA 已演练：0.2.26→0.2.31 升级（迁移 305→307），回滚回 0.2.26，第二次回滚被拒绝，再次升级 13 秒后健康。演练中发现快照名大小写的问题，已修复后重测。

## 4. 备份、异机副本与恢复演练（coco 决定，默认开启）

- **服务器上加密**：每天 03:17 UTC 运行 `ops/backup.sh daily`（`cron.example`）。
  - `pg_dump -Fc` 和 app-data 先用 gpg **公钥**加密，再写入 `/var/backups/fluxgate-sub2api`。这个目录不在容器卷里。
  - `.env` 也一起加密成 `.env.gpg`（QA 第 3 轮第 3 项）：恢复必须用原来的 `TOTP_ENCRYPTION_KEY` 和 `JWT_SECRET`，否则两步验证解不开。演练时用 `ops/env-check.sh` 检查能解开、变量齐全，只打印变量名和个数。
  - 导出用专门的只读角色 `sub2api_backup`（只属于 `pg_read_all_data`，没有口令，只能经容器本地 socket 登录；initdb 创建），不用超级用户（凭据控制第 2 项）。应用角色 `sub2api` 也不是超级用户。
  - 同时生成 `.counts`（每表行数）和 MANIFEST（大小、sha256、收件人 key id）。
  - 本机保留 14 天，且至少保留最新的 3 份。只清理自己生成的文件。
  - 服务器上只有公钥，每次备份都会检查本机没有私钥：除了脚本自己的临时 keyring，还检查 root 和每个账号的 `~/.gnupg`（`private-keys-v1.d`、`secring.gpg`），发现就失败并告警（安全复核 S4）。这项自动检查只覆盖默认位置；切换前另做一次全盘查找（RUNBOOK §7 第 8 项）。
  - 仓库不再带旧的测试公钥 `ops/backup-pubkey.asc`。业主公钥放进去之前，备份会失败并告警，不会用业主没有的密钥加密。
- **异机副本在业主工作站**（这台 Windows，F:），不用 S3：
  - 工作站每天按计划用 SFTP 拉取加密文件，到 `F:\fluxgate-backups\sub2api\`（只有当前用户可读），用的是 `ops/pull-backups.sh`。
  - 拉取用**专用账号** `fluxgate-pull`：没有 sudo，被 chroot 在 `/var/backups/fluxgate-sub2api`，只允许只读的 internal-sftp（`ForceCommand internal-sftp -R`、`DisableForwarding yes`），只在 `fluxgate-backup` 组里；拉取时 `PULL_SRC=/`。隔离栈上用同一个 Match 块的 sshd 测过：拉取和哈希都通过，上传、建目录、删除、看 `/etc`、端口转发都被拒绝（安全复核 S7，`reports\s7-chroot.txt`）。这项测试通过之后才在生产启用这个账号；工作站用它自己的一把 key（`~/.ssh/fluxgate-backup-pull`），不用运维账号和 `~/.ssh/fluxgate`（RUNBOOK §2）。
  - 不信任服务器给的文件名（安全复核 S7）：只拉 MANIFEST 里列出、且符合固定命名格式的文件（拒绝 `/` 和 `..`）；`.counts` 也写进 MANIFEST，和密文一样核对 sha256；读不到 MANIFEST 或列表、有任何被拒或校验失败的文件，都以非零退出。负面测试 `ops/test/pull-backups-test.sh`（替身服务器，10 项）。
  - 服务器上用 `BACKUP_PULL_GROUP` 让拉取账号能读这些密文（0640），别的权限不变。
  - 工作站关机时，服务器照常保留本地副本，下次拉取会补齐。
- **私钥**：
  - 业主用一条命令生成，放在 `F:\owner-keys\fluxgate-backup\`。这个文件夹不在任何 bot 或 worker 的目录下，也不在同步文件夹里。
  - 私钥带口令，口令只有业主知道，不写在这台机器上的任何地方。
  - 私钥文件的第二份放在业主的密码管理器或 U 盘里。
  - gpg-agent 不缓存口令：私钥目录的 `gpg-agent.conf` 设 `default-cache-ttl 0` 和 `max-cache-ttl 0`，每次用完运行 `gpgconf --kill gpg-agent`（安全复核 S5，OWNER-GUIDE B）。否则同一 Windows 用户下的任何程序都能在口令输入后直接解密。
  - 服务器上永远只有公钥。
- **业主要做的**：用一条命令生成备份密钥，设一个只有你知道的强口令（至少 20 个随机字符，或 6 个 diceware 单词，存在你的密码管理器里），把私钥文件另存一份到密码管理器或 U 盘，并在每季度的恢复演练时来输入口令（步骤见 [OWNER-GUIDE.md](OWNER-GUIDE.md)）。
- **恢复演练**：
  - 每季度用真私钥做一次，业主在场输入口令。由人执行解密，脚本只负责恢复和比较：
    ```sh
    gpg -d X.db.dump.gpg | bash ops/restore-drill.sh X.counts
    ```
  - 数据恢复到同一镜像的临时容器（internal 网络，不开端口），用 `--no-owner --no-privileges`（备份里可能有临时容器没有的角色授权，如 QA 的只读账号），逐表比较行数并记录耗时，容器用完即删（RUNBOOK §3）。
  - 行数不一致时退出码非零（安全复核 S3；`ops/test/restore-drill-test.sh` 用合成库验证：一致为 0、不一致为 1）。
- **QA 结果**（隔离栈，用的是**只用于测试**的密钥对，与生产无关）：
  - 备份用时 2 秒：库 545,116 B，app-data 28,054 B。
  - 恢复用时 2 秒：105 张表行数全部一致（共 395 行）。
  - 拉取脚本（S7 修复后，SFTP 替身服务器）：正常文件全部按 sha256 校验通过；`../` 和带 `/` 的名字、不在 MANIFEST 里的文件、被改过的 `.counts` 和密文、列表或 MANIFEST 读取失败都按预期处理（10/10）。
- **旧 M2 材料**：F: 受限目录里那把旧的 gnupg 私钥没有口令，而且和复制到 F: 的加密备份放在同一台机器上。它应当按同一规则处理：加上口令，备份副本不和私钥放在同一处。这一步会碰到现有的受保护备份，需要业主确认，本次不动。

## 5. 监控、告警与日志

- compose 健康检查覆盖三个服务。`ops/monitor.sh` 每 5 分钟检查一次：
  - 容器健康；
  - `127.0.0.1:18090/health`；
  - 外部 `https://fluxgate.tech/health`；
  - 磁盘使用低于 85%；
  - 最新备份不超过 26 小时；
  - Redis 带密码 `PING`（Redis 挂了单独告警）；
  - 访问日志里新增的 429（nginx 限流）达到阈值就告警（error_log 改成 crit 之后，限流拒绝不再进 error.log）。
- 每天一次负余额汇总（`ops/negative-balance.sh`，只有用户 id 和金额），处理步骤见 RUNBOOK §8。
- 只在状态变化时告警（coco 决定）：`ops/alert.sh` 从 0600 的 `.env` 读取唯一的 `ALERT_WEBHOOK_URL`，POST 一段 JSON：`{"host","check","state","time","text"}`，内容里没有任何密钥。
- 生产环境用 release bot（fluxgate-release）的 Orca webhook，由协调人转发到业主的聊天，不需要业主新开账号。URL 在部署生产时通过 0600 文件给我们。
- 隔离栈用本地的测试接收端。QA 已验证收到的 JSON 格式正确。
- QA 测试：先报 PROBLEM，同一故障不重复告警，恢复后报 RECOVERED，webhook 共收到 2 次。
- 日志：Docker json-file 20m×5；nginx 的访问日志格式是 `fg_noquery`（不含查询串、Authorization 和 Cookie），并带上游状态、上游地址、耗时、请求长度和请求 id（`rid=`，也作为 `X-Request-ID` 传给 sub2api，应用日志里同一个值）。
- nginx error_log 在 http 层和每个 server 上都是 **crit**（QA 7.5，2026-12-22）：nginx 按请求写的错误行（413、上游错误、限流）会带上完整请求行和查询串，没有指令能去掉。nginx.conf 的 main 层保持 error，只记启动和配置错误。排查改用访问日志（RUNBOOK §8）。
- 查询串里带凭据的 API 请求（`key`、`api_key`、`token`、`access_token`、`refresh_token`、`password`、`secret` 等，名字带 `%` 的也算）在 server 层的 rewrite 阶段直接返回固定的 400 `{"error":"credentials_in_query"}`，早于选 location、413 检查、限流和代理，凭据既不进 nginx 日志，也不进上游和应用日志（凭据控制第 4 项；安全的 5 项修改都已加上；`tools/deploy-check/compat-check.sh` 用金丝雀验证）。唯一读查询串 token 的 API `/api/v1/settings/email-unsubscribe` 精确豁免。
- **nginx 限流：路由到 zone 的对应**（QA cf1f2ce，2026-12-22；按客户端地址计，`fluxgate-limits.conf`；公网主机 `fluxgate-sub2api.conf` 和管理域名 `pool.hardened.conf` 相同，管理域名目前一律 403）。deploy-check 逐条断言，compat-check 实测 `/auth/me` 连发 30 次没有 429、注册连发 12 次出现 429：

  | 路由 | zone | 速率 / 突发 |
  | --- | --- | --- |
  | `POST /api/v1/auth/login`（密码登录） | `fg_auth` + `fg_login` | 10/分钟、突发 10；且 5/分钟、突发 5 |
  | `/api/v1/auth/me`、`/auth/refresh`、`/auth/logout`、`/auth/revoke-all-sessions`、`/auth/oauth/bind-token`（控制台自己调用的会话路由。只有 `me` 是只读；`refresh` 换发令牌，`logout` 和 `revoke-all-sessions` 撤销令牌，`bind-token` 写 cookie。除 `logout` 外都要有效令牌，都不接受密码或验证码） | `fg_api` | 20/秒、突发 40 |
  | `/api/v1/auth/` 其余全部（`login/2fa`、passkey 登录、`register`、`send-verify-code`、`forgot-password`、`reset-password`、邀请码和优惠码校验、OAuth 各路由） | `fg_auth` | 10/分钟、突发 10 |
  | `/api/v1/admin/`（只在管理域名上；公网主机 404） | `fg_admin` | 5/秒、突发 20 |
  | `/api/v1/` 其余、`/api/v1/keys`、退订链接 | `fg_api` | 20/秒、突发 40 |

  改动原因：`/auth/me` 原来在 `fg_auth` 下，控制台每个页面都会调用它，QA 经生产 nginx 配置三次看到仪表盘空白；同一出口地址后面的几个用户会互相把对方的仪表盘弄空。sub2api 自己对 refresh 有限流（每个地址每分钟 30 次，Redis 出错时拒绝）。`logout` 不需要令牌，空请求也返回 200，应用自己不限流，每次写一条审计记录；同一地址的上限因此从每分钟 10 次变成每秒 20 次。**`logout` 不单独设更低的速率**：能造成的只是多出审计行（保留 180 天，不影响回滚保护，它只看管理接口），而控制台退出时被 429 挡住反而会让用户以为没退出；这个决定写在这里，以后要收紧就给它单独一个 location 和更低的 zone（安全复核 58f99bf 第 7 项）。
- **隔离栈和 PR 唯一有意的差别：没有 `fg_login` 那几行**（QA 的所有登录都来自 127.0.0.1，会互相触发 429）。同步脚本只删掉 `limit_req zone=fg_login` 这一行（`fluxgate-sub2api.conf` 和 `pool.hardened.conf` 各一行），其余文件逐字节相同，同步后用 cmp 核对。选这种做法而不是在 QA 上用 geo/map 豁免 127.0.0.1：那样要改限流 key，`fluxgate-limits.conf` 就和生产不一样了；删一行的差别更小，也更容易核对。登录限速本身由 deploy-check 的测试 nginx 实测（上表）。
- PostgreSQL：`log_statement=none`，`log_parameter_max_length_on_error=0`（默认值，出错时不记参数）。应用日志用默认的 info 级别，不记录请求体和 Authorization（QA 两次日志导出核对过）。

## 6. 回退

- 切换后，new-api 和 S-old 只**停止**、不删除，保留 **30 天**（coco 决定）。到期后的清理另行确认。nginx 用 `switch-site.sh` 指回旧站点即可回退。
- **回退不把新系统账务写入旧网关。人工补余额只发到合格用户的新账号。** 切换后在新栈上发生的一切（注册、key、充值、用量、余额）回退后都会丢失，也不会写回旧系统。回退之前要先导出新栈的这些数据，供人工核对。应用的升级回滚和灾备恢复仍按 RUNBOOK §6 和 §4。

## 7. 新建与提升 S-old 的比较

结论：**新建更安全。**

| 方面 | 提升 S-old | 新建 |
| --- | --- | --- |
| 数据库角色 | 应用用户就是 POSTGRES_USER（超级用户），不符合底线第 6 项，改动要在现网库上动角色 | 初始化时就是非超级用户 |
| 镜像固定 | postgres、redis 只有 tag（override 是 17-alpine，base 写的是 18-alpine） | 三个镜像都按 digest 固定 |
| 残留 | 4 张非标准表（含 `users_pw_backup`）、管理员余额 1,000,994.63、兑换码，以及 new-api 上游 key（485 条用量） | 无 |
| 对现网的影响 | S-old 正在为 new-api 提供上游。改设置、升级到 0.2.31 或停机整理都会立即影响线上流量。2 核 3.8 GB 的主机上很难不停机完成整改 | 与现网并行搭建，切换前不碰现网 |
| 新建要付出的 | — | 重建 1 个分组和 1 个上游账号（少量手工操作）；业主需要在新后台重新接受合规承诺 |

S-old 在 new-api 下线之前保持原样。下线后**停用**（不删除）它的上游 key 和容器，这一步要业主确认，加密备份全部保留。

## 8. 从 S-old 带过来的配置

- 只在新后台**重新录入**，不复制表：
  - 分组：改名为 `fluxgate-anthropic`，倍率 **0.3**（业主本人 2026-12-22 定的“三折”；写在 `ops/owner-decisions.env`，见 §14 第 6 项、§19），`claude_code_only=true`，不设降级分组（业主 2026-12-24：只允许 Claude Code，避免一键检测网站伪造的请求连累共用的上游账号）；
  - 上游账号：anthropic；
  - 必要的设置。
- 上游凭据由业主本人在新后台录入，不经过文件或邮件。S-old 账号原来用的 socks5 代理：**保留**（coco 2026-12-22 决定：上游账号在切换前后看到同一个出口地址）。新栈里的条目名为 `s-old-socks5`，它的地址、端口、用户名和密码不进仓库、聊天、邮件或报告；业主在后台自己录入，或在业主批准的上线确认单有那一行时由 worker 从 S-old 库复制（RUNBOOK §1“第 1 步”第 5、7 项）。账号绝不改成直连。
- 合规承诺不能带过来，必须重新接受（§13）。

S-old 残留清理清单（恢复副本只读核对的结果）。原则是能停用就不删除；每一次删除或重新初始化都是单独的一步，需要业主确认；加密备份一律保留：

1. new-api 上游 key（id 1）：new-api 下线后**停用**。
2. 管理员 1 的测试余额和兑换码：停用兑换码；余额是否清零由 coco 决定。
3. 表 `users_pw_backup`、`groups_video_price_backup_220`、`scheduled_test_*`：保持不动。如要删，先由业主确认，再单独删除。
4. 重新初始化 S-old：会失去分组、渠道、设置和 12-08 的合规确认记录，**不建议**。

## 9. 切换时会坏的东西

- 官网：旧的 `/api/pricing`、`/api/status`、fg-auth、gate、fg-nav 都不存在了。新官网（main 上的 `site/`）改用 sub2api 原生接口，要和新栈同时上线。
- 登录：new-api 的会话和 OAuth（`/oauth/*`、`/sign-in`）失效，用户需要在 sub2api 重新注册。Google 回调改为 `/api/v1/auth/oauth/google/callback`，需要在 Google 控制台登记。
- 桌面客户端：业主 2026-12-23 砍掉旧客户端项目；2026-12-24 决定让用户下载新客户端，放在 `/client/`，单独发布（§16）。旧客户端的 14 个桌面接口不存在：点登录看到静态停用提示页，刷新令牌得到 401 后清掉会话，其余桌面接口返回 503（§16）。
- 客户的 key：切换时旧 key 失效。用户重新注册并领取新 key；旧库加密备份保留 30 天，正余额核实后人工补发，测试账号不补。（2026-12-21 快照：9 位客户有启用中的 key，3 位客户有正余额，没有充值记录；仅供历史参考。）告知和补余额的安排见 [NOTICE-AND-REFUNDS.md](NOTICE-AND-REFUNDS.md)。
- 价格：按官方价上线后，部分模型的价格会变（§11）。
- 支付回调和 new-api 管理接口：nginx 返回 503 或 404（已有的路由表和 deploy-check 覆盖这些）。

## 10. 老用户：不导入（所有者 2026-12-22 决定）

- 切换时旧 key 失效。用户重新注册并领取新 key；旧库加密备份保留 30 天，正余额核实后人工补发，测试账号不补。
- 告知（切换前一晚发邮件并在旧控制台置顶，所有者 2026-12-23 批准从提前 7 天缩短为提前一天；T = 美东时间 2026 年 12 月 24 日）和人工补余额（申请截止 D = T 加 21 天，即美东时间 2027 年 1 月 14 日，T 加 30 天前核对完，全部由所有者本人办理，按原金额补，测试账号不补）的安排和措辞见 [NOTICE-AND-REFUNDS.md](NOTICE-AND-REFUNDS.md)（gateway 起草、所有者已定；改动由 gateway 和 release 两边一起改）。
- 历史参考（2026-12-21 12:23Z 备份的快照，恢复副本已于 02:08:26Z 销毁）：N-old 共有 29 个用户，都未删除，28 个启用；role 1 有 28 个，管理员 1 个；启用的客户 27 个；有消费记录的客户 4 个（14 天内都有），正余额 3 个，有启用 key 的 9 个，充值 0 次。
- 之前的可选导入方案（一次性导入脚本、审计 CSV、测试号特判、只导入批准的余额）已作废，不再执行。

## 11. 计价与上线范围

- 计价规则（上游原生）：
  - `total_cost` 先按分组 `model_pricing` 计算，没有则用渠道 `model_pricing`，再没有则用基础价；
  - `actual_cost = total_cost × 分组倍率`。
  - 只有在基础价就是官方价、折扣用分组倍率、没有覆盖、也没有用户专属倍率时，"官方价与实收"两列才有原生意义。
- 上线范围（coco 决定，2026-12-22；业主 2026-12-23 加上 Opus 5.6 和 Sonnet 5.6，2026-12-24 去掉 Sonnet 4.5、加上 Fable 5.2，§19）：上架 **11 个模型**，都按官方美元基础价，分组倍率 0.3：
  - 8 个有官方价的模型用 0.2.31 自带的官方价（含官方长上下文档位）：claude-fable-5-2（8、40，缓存读 0.2、写 10 / 16，整个 100 万窗口同一个价；业主 2026-12-24）、claude-opus-4-8、claude-opus-5-5、claude-opus-4-5-20251101、claude-opus-4-6、claude-opus-4-7、claude-haiku-4-5-20251001、claude-haiku-5-5。
  - claude-sonnet-5 用分组同名 token 价卡（另由下面的官方价文件给官方平价），按供应商公布价：输入 2、输出 10、缓存读 0.2、5 分钟写 2.5、1 小时写 4（美元/百万 token）。来源 https://platform.claude.com/docs/en/models/sonnet-5/overview（网关 `pricing-and-groups.json`）。
  - **Sonnet 4.5 已下架**（业主 2026-12-24）：Anthropic 在 2026-11-30 停用了它，真实上游返回 404。它的渠道区间价卡一起去掉，渠道不再有自己的价卡。下面隔离栈的核对记录里仍有它，是当时的结果。
  - **Opus 4.5 要在 2027-01-22 之前下架**：Anthropic 已宣布在那天停用。做法和 RUNBOOK §7 去掉一个模型相同。
  - claude-opus-5-6 和 claude-sonnet-5-6（业主 2026-12-23 决定，coco 转达；ID、价格和形式都按 gateway 给的值，来源是 Anthropic 的模型页，见 gateway `sub2api-initial-config/NEW-MODELS-5-6.md`；这两款没有带日期的快照 ID）：和 Sonnet 5 一样用分组同名 token 价卡，官方价（美元/百万 token，输入、输出、缓存读、5 分钟写、1 小时写）：
    - claude-opus-5-6：4、20、0.2、5、8；按 0.3 实收 1.2、6、0.06、1.5、2.4；人民币（× 7，§19）8.4、42、0.42、10.5、16.8。
    - claude-sonnet-5-6：2、10、0.1、2.5、4；按 0.3 实收 0.6、3、0.03、0.75、1.2；人民币 4.2、21、0.21、5.25、8.4。Sonnet 5.6 的缓存读是 0.1（两款都是输入的 0.05 倍），不是 0.2。
    - 两款都没有长上下文档位，整个 100 万窗口同一个价；旧站没有这两款的价格，无法对照。
  - 官方价文件 `pricing/claude-flat-prices.json`（gateway 的文件，原样放进仓库，sha256 由 `ops/check-models.sh` 核对）：0.2.31 自带的价目里没有 claude-opus-5-6、claude-sonnet-5-6 和 claude-sonnet-5，文件给这三款设官方平价、长上下文倍数为 1。没有它时，Sonnet 5 超过 200k 的请求可能经 Sonnet 4 的兜底按 2 倍 / 1.5 倍计费，广场的官方价也会显示成 3 / 15。其他 7 个模型不受影响。compose 把 `pricing/` 只读挂到 `/etc/sub2api/pricing`，用 `PRICING_OVERRIDE_FILE` 指向这个文件；第一次设置要重建应用容器，以后同一路径的内容改动约 10 分钟内重新加载（日志 `Custom pricing files changed, reloaded`）；JSON 无效时保留旧数据，文件不在时这一层被清空。生产上它随第 0 步的部署一起到位。
  - 渠道 `fluxgate-anthropic-standard` 和每个服务这个分组的上游账号的模型映射里，两款都是映射到自己（`admin-config.sh` 按 `ops/priced-models.txt` 写）；分组的模型白名单（`model_allowlist`）是关闭的，不用加；Beta 策略保持默认，白名单外的模型照旧返回 404。
  - 已知限制（coco 接受，都不阻塞上线；gateway 2026-12-23）：
    - Opus 5.6 和 Sonnet 5.6 经 /v1/chat/completions 且带 reasoning_effort 的请求，0.2.31 走通用 thinking 分支；如果上游不接受手动 thinking 预算，这类请求会失败。普通对话和原生 /v1/messages 不受影响。
    - /v1/chat/completions 未指定输出上限时默认 8192 token，需要更长输出时客户端要显式指定。
    - Opus 5.6 和 Fable 5.2 要求上游组织满足 Anthropic 的 30 天数据保留要求或零数据保留资格，否则上游返回 400；切换当天实测，失败则该款不进白名单，其余照常上线。
    - Opus 5.5 支持 fast mode：在 /v1/messages 请求里加 "speed": "fast"，按官方 fast 价计费，输入 8、输出 40 美元/百万（缓存金额同样加倍），乘 0.3 后实收 2.4 / 12，人民币 16.8 / 84；上游回报按标准速度处理时按标准价。/v1/chat/completions 不传 speed，总是标准速度和标准价。
    - Opus 5.6 的 fast mode 在我们使用的第一方 Claude API 上不提供，带 speed: "fast" 的请求会被上游拒绝。Fable 5.2 也支持 fast，按 2 倍计费：官方 16 / 80，乘 0.3 后实收 4.8 / 24，人民币 33.6 / 168；没有在真实上游上测过。其余 8 款没有 fast 档。
    - 所以任何 Opus 价卡都不能把 `fast_multiplier` 设成 1；留空即官方的 2 倍。`ops/check-models.sh` 检查分组和渠道里每张 Opus 价卡的 `fast_multiplier` 是空或 2。
  - 切换当天任一个新模型在真实上游账号上失败，按 RUNBOOK §7 去掉它，其余模型照常上线（coco 决定，§19）。
  - 不上架：Mythos 5.2、Opus 5、Sonnet 5.5、Sonnet 4.6。N-old 恢复副本里这 4 个和 Sonnet 5 都没有任何成功计费记录（12-09 至 12-21 共 485 次计费，全部来自 Haiku 4.5、Haiku 5.5、Opus 5.5、Opus 4.6）。以后要上架，由业主在后台按完整模型名建分组 token 价卡，核对实际扣费后再加入白名单。
  - 绝不使用零价或空价卡，不导入 new-api 的兜底价。
  - 白名单在上游账号的 `model_mapping` 里（11 个），渠道列出同样的 11 个；不在白名单的模型返回 404。**启动条件（gateway）**：每个启用的渠道和上游账号的白名单只能是这 11 个定了价的模型，因为没定价的模型能通过资格检查且没有额度限制。切换前用 `ops/check-models.sh` 检查（RUNBOOK §7），和“每个启用的模型都有价格”同一行。隔离栈已核对（9 个模型时，2026-12-22）：账号 1 和渠道 1 都正好是当时的 9 个，广场里 9 个都有价格、没有别的模型；加上两个新模型后按 RUNBOOK §9 再核对一次。渠道的 `restrict_models` 保持关闭：打开后只允许渠道价卡里列出的模型，而渠道没有价卡，所有模型都会被拒绝。
- 分组倍率：**0.3**，即实收 = 官方美元价 × 0.3。这是业主本人 2026-12-22 定的“三折”，取代 coco 早先定的 0.275（§19）。网关文件里的占位「待业主定」且 `importable=false`，不直接导入；倍率由 `ops/admin-config.sh` 按 `ops/owner-decisions.env` 设置。业主可以随时在后台改，改了要同时提交一行 `owner-decisions.env`（OWNER-GUIDE）。
- 价格变化：
  - Haiku 4.5 现在按官方价的 2 倍（输入）和 4 倍（输出）卖，缓存按输入计费；上线后按官方价，缓存读写分开计费；
  - Opus 5.5 和 Haiku 5.5 现在约为官方价的 0.27 倍（1/3.65 ≈ 0.27397）；
  - **已知差异：Opus 5.5 和 Haiku 5.5 按官方价三折后比旧站贵**（gateway 按 0.3 重算，`sub2api-initial-config/LAUNCH-PRICES.md`，2026-12-22）：
    - 输入、输出、缓存读和 5 分钟缓存写入贵约 9.5%（含 Haiku 5.5 超过 10 万的长档）：旧站按官方价 ÷ 3.65 收，0.3 是它的 1.095 倍。
    - 1 小时缓存写入贵约 75%：旧站按 5 分钟写入价收，新站按官方价（5 分钟写入价的 1.6 倍）。
    - 按 2026-12-09 至 12-21 的真实用量：这两款没有 1 小时缓存写入；合计 $1.784380，按新价约 $1.953896，约 12 天多 $0.17。
    - 其余可对照的模型（Opus 4.5 到 4.8、Sonnet 4.5、Haiku 4.5）每一项都更便宜。Sonnet 5 在旧站没有公开价格，无法对照。
    - 倍率 0.275 时（coco 早先的数字）这两处是约 0.4% 和约 61%，coco 当时接受。
  - 逐模型对照表见网关的 `sub2api-initial-config/PRICE-CHANGES.md` 和 `pricing-and-groups.json`。
  - 价目表在上线前交给业主，不阻塞本方案和隔离验收；切换时间由所有者在新系统验收后定（注明时区；2026-12-22，§18）。
- **隔离栈计费核对结果**（2026-12-22，mock 上游，倍率 0.275，证据在 `F:\fluxgate-build-tmp\sub2api-fresh\reports\billing\`；上线倍率 0.3 只换 `actual_cost` 的系数，公式相同）：
  - 9 个模型（加入 Opus 5.6、Sonnet 5.6 之前）、流式和非流式：官方价 × 用量 = `total_cost`；`total_cost` × 0.275 = `actual_cost`；钱包扣款等于 `actual_cost` 之和；广场显示价 × 用量 = `total_cost`。
  - Haiku 4.5 缓存读（0.1）和缓存写（5 分钟 1.25、1 小时 2）分开按官方价计费。
  - Opus 5.5 和 Haiku 5.5 按完整官方价，1 小时写是 5 分钟写的 1.6 倍；Haiku 5.5 超过 100k 按官方长档。
  - Sonnet 4.5 加区间卡后：C05（21 万输入含缓存）$1.05 / 实收 $0.28875，C06 $1.4025 / $0.3856875；边界 200000 输入 $0.615，200001 输入 $1.222506。`long_context_billing_applied` 即使命中长档也是 false，不能用来验收。
  - 白名单外的 Sonnet 4.6、Mythos 5.2 返回 404，不计费。
  - 余额为负：余额 0.60（高于 0.50 预留）时一次大请求扣 0.6875，余额到 -0.0875；下一次请求返回 403 insufficient balance（§12）。
- **上线阻断检查（11 次调用，用真的 Claude Code）**：
  - 时机：生产新栈配置完、管理员设置完成之后，DNS/nginx 切流量之前。
  - 账号：专用测试用户，放在 `fluxgate-anthropic`，用小额余额作为花费上限。key 在切换当天创建，只通过 0600 的 qa-access 文件交给 QA。
  - 内容：对 11 个模型各用真的 Claude Code 发 1 次请求，只做这 11 次。每次记录 usage 记录，并核对 `total_cost`、`actual_cost` 与官方价。
  - 2026-12-24 起分组只接受 Claude Code，原定的非流式、`/v1/chat/completions`、`reasoning_effort`、`"speed": "fast"` 的单独调用都不再做（RUNBOOK §7 写了原因）。没有实测的这几项，只有价卡和隔离栈的核对结果。
  - 2026-12-24 切换前已经做过一遍（Claude Code 2.1.354，经管理隧道，没有经过公网 nginx）：10 个模型都有正常回复，`total_cost` 等于官方价 × 用量，`actual_cost` 等于 `total_cost` × 0.3；Sonnet 4.5 失败，随后下架。切换当天仍要经 nginx 再做一遍。同一天加上的 Fable 5.2 随后用同样办法单独测过一次，正常回复。
  - 11 次全部通过后才切流量。例外（coco 决定，2026-12-23；后来加上的 Fable 5.2 照同样办法）：Opus 5.6、Sonnet 5.6 或 Fable 5.2 在真实上游账号上失败时，只把这个模型从白名单去掉，其余模型照常上线，不阻塞切换；报告 coco，由 coco 告诉业主（RUNBOOK §7）。用完把 key **停用**（不删除）。

## 12. 余额为负与售价（coco 决定，不再阻塞上线）

1. **余额为负**：接受上游语义，不打补丁。最终结算的第二次扣款不带余额条件（`usage_billing_repo.go:245-274`，0.2.26 源码与 0.2.31 行号相同）。用下面的设置降低发生的概率，小额负数由管理员处理：
   - `compose.yml`：
     - 余额预留用上游默认值（0.000001），不设 `BILLING_MINIMUM_BALANCE_RESERVE`（coco 最终决定，2026-12-22；deploy-check 断言没有这个变量）；
     - `BILLING_INFLIGHT_RESERVATION_ENABLED=true`：在途请求按估算金额在 Redis 里预留，防止并发请求看到同一份余额；
     - `BILLING_INFLIGHT_RESERVATION_FAIL_CLOSED_ON_UNPRICED=true`：无法定价的请求直接拒绝，不会漏计费。
   - 后台：`default_concurrency` 和全部 7 个注册来源的默认并发（`auth_source_default_{dingtalk,email,github,google,linuxdo,oidc,wechat}_concurrency`，没启用的来源也算）共 8 个值都设为 3（这是每个用户的并发上限；coco 定 3，不是上游默认的 5，绝不设 0；以后可以在后台按用户调整）。切换前按 RUNBOOK §7 的“并发上限”一行检查。隔离栈 2026-12-22 发现其中 6 个来源仍是 5，QA 窗口结束后改成 3。
   - 每把 key 的并发：上游没有单 key 的并发上限，只有用户可以自己设的 USD 额度和 5h/1d/7d 限额（默认 0，即不限），所以并发由每个用户的上限约束。
   - 隔离测试（mock 上游返回固定 usage，小余额、并发请求加一个流式请求）在管理员解锁后运行，用来记录实际的透支幅度。
   - **已知风险：每个用户最多透支多少**（gateway `sub2api-initial-config/MAX-OVERDRAFT.md`）。下面是按一批估算，不是硬上限，并发 3。**金额先按倍率 1 算，作为上限示例**；括号里是按上线倍率 0.3 算的精确值：
     - 最坏的模型是 claude-fable-5-2（100 万输入、12.8 万输出，8 / 40 美元每百万 token；2026-12-24 上架，之前是 claude-opus-4-6、4-7、4-8）。单个最坏请求：普通输入 $13.12（$3.94），输入全是 1 小时缓存写时 $21.12（$6.34）。一批 3 个：$39.36（$11.81），最坏 $63.36（$19.01）。以上是标准速度；Fable 5.2 开 fast 时全部加倍，一批最坏 $126.72（$38.02）。Opus 5.6（4 / 20）和 Sonnet 5.6（2 / 10）的上下文和输出上限与此相同（100 万、12.8 万，见官方价文件），单价更低，所以不改变这个最坏值。
     - 普通的 Claude Code 调用约 $0.03–0.07（$0.009–0.021），一批 3 个约 $0.08–0.21（$0.024–0.063）。
     - 为什么不是上限：结算是异步的，可能放进不止一批；鉴权快照最多滞后 300 秒；第一个在途请求不检查；没定价的模型、Redis 故障和 simple 模式都是放行；用户专属并发会改变批的大小；以上数字随分组倍率线性变化（业主以后在后台改倍率，实际金额按比例跟着变）。
     - QA 实测（隔离栈，余额从 $0.01 开始，并发 3，默认预留）：两次分别到 -$3.268 和 -$9.824；排队请求的两轮（6 个、10 个并发）都停在 -$9.81 左右，多出来的排队请求被拒绝。
     - **安全的最终结论（2026-12-22）：中等，接受，不阻塞上线。** 每个用户的透支被限制在大约 3 个请求的实际花费以内（按倍率 1 算的上限：每批最坏 $24.60 到 $39.60；按上线倍率 0.3 是 $7.38 到 $11.88；这是上架 Fable 5.2 之前的数字，之后是 $39.36 到 $63.36，0.3 倍率下 $11.81 到 $19.01，Fable 开 fast 时再加倍，安全结论没有重新评过）；空出一个并发位和扣款落地之间有大约 12 ms 的竞争窗口，偶尔会多放进一个请求，透支仍然有界。
     - 应对：每天的负余额告警（§5），按 RUNBOOK §8 处理（停用用户或把并发改成 1，告诉业主结算，结算后恢复）。
   - **发现 G4**：排队中的请求因余额不足被拒时，HTTP 状态是 200，错误只在流里面。客户端（桌面和官网操练场）必须把流里的错误当作失败处理。
2. **售价**：见 §11，coco 决定。

## 13. 管理员合规承诺

- 上游版本 v2026.06.10。未接受时，管理和支付管理路由返回 423（`ADMIN_COMPLIANCE_ACK_REQUIRED`）；注册、`/v1` 和计费不受影响。
- 在任何生产管理操作之前，业主本人（或业主指定的管理员）要在后台阅读并接受。我们不代任何人接受，也不在数据库或代码里绕过。
- 要特别注意 §4.3：在缺乏必要授权、资质、备案、许可、评估或合同安排的情况下，不得向公众或不特定对象提供 API 中转、模型调用转售或付费调用等服务。是否满足这些条件由业主判断。
- 12-08 在 S-old 上的那次接受是否属于业主本人，正在问业主。

## 14. 管理后台配置（业主已在隔离栈接受承诺；隔离栈已按此配置，2026-12-22）

分工（coco 定，2026-12-22）：业主只做必须本人做的事：接受合规承诺、首次登录后改管理员密码（改之前 root 能用 `.env` 里的初始密码登录）、录入上游凭据，接受承诺之后再给 worker 建一把 1 天有效的管理密钥（只有用登录会话的管理员能建）并放到服务器的 root 专用文件里，当天撤销。其余各项由 worker 用这把密钥经管理 API 设置，命令是 `ops/admin-config.sh`（先 `plan` 再 `apply`），结果由 `ops/check-models.sh` 和 RUNBOOK §7 核对。步骤见 RUNBOOK §1“第 1 步”。不直接写数据库。

| # | 设置或操作 | 谁做 | 值 |
| --- | --- | --- | --- |
| 1 | `registration_enabled` | worker | **开启**（coco 决定，和现网一样）；新安装默认是关闭的，所以要改 |
| 2 | `default_balance`、各注册来源的赠送、默认并发 | worker | 余额 0，不赠送；`default_concurrency` 和各来源的并发都设为 3（§12） |
| 3 | `channel_monitor_hide_user_ranking` | worker | true |
| 4 | `payment_enabled` | worker（保持） | 保持 false（默认） |
| 5 | `subscription_enabled` | worker | **改为 false**（默认是开启的，会留下一个点了没用的"续费"按钮） |
| 6 | 分组 | worker（倍率取自 `ops/owner-decisions.env`） | `fluxgate-anthropic`，**描述留空**（广场对所有人显示；切换前 `check-models.sh` 检查），anthropic，倍率 **0.3**（业主本人定的“三折”，§19；业主可以随时在后台改）：写在 `ops/owner-decisions.env` 的 `GROUP_RATE_MULTIPLIER`，`ops/admin-config.sh` 按它设置；文件里是 `PENDING_OWNER` 或无效值，或分组倍率和它不同，切换前 `check-models.sh` 就失败，`claude_code_only=true`（不设降级分组；`check-models.sh` 检查），长上下文计价开启，Sonnet 5、Opus 5.6、Sonnet 5.6 三张同名价卡（§11），不设用户专属倍率。业主建的分组「内测」保持原样，用途待业主说明 |
| 7 | 上游账号 | **业主**录入凭据；worker 挂分组、设白名单 | 业主在后台录入（OAuth 授权），代理选 `s-old-socks5`（§8）；worker 经管理 API 对代理探测一次（失败就停，不改直连），再把账号挂到这个分组、设好 11 个模型的白名单，凭据不经过 worker；切换前检查每个启用账号都用 `s-old-socks5` |
| 8 | 渠道和价卡 | worker | 渠道 `fluxgate-anthropic-standard` 关联这个分组，列出 11 个模型；不设渠道价卡（§11），用官方基础价，不加覆盖 |
| 9 | `model_plaza_enabled` / `model_plaza_require_auth` | worker | true / false |
| 10 | Google 登录 | **业主**（可选，含 client secret） | 回调 `https://fluxgate.tech/api/v1/auth/oauth/google/callback`（可选） |
| 11 | 站名和 logo | worker | `Fluxgate`，`https://fluxgate.tech/brand/logo.svg?v=2` |
| 12 | `contact_info` | worker（业主给文字时） | 业主给的话就填，会显示在官网页脚 |
| 13 | `login_agreement_documents` | worker（保持不配） | 不配置，官网不显示协议链接 |
| 14 | `balance_low_notify_recharge_url` | worker（检查） | 不要填 `/purchase` |
| 15 | 人工加余额 | 管理员（日常，不属于第 1 步） | 只由管理员在用户页操作，逐笔核对 |
| 16 | `totp_enabled` / `step_up_enabled` | worker（保持 false） | false / false（上游默认）。**首发关闭两步验证**（coco 决定，2026-12-22）：sub2api 0.2.31 没有恢复码，也没有管理员重置；上游加上其中任何一个时再考虑开启。`TOTP_ENCRYPTION_KEY` 照旧固定在 `.env` 里（§1）。切换前按 RUNBOOK §7 检查两个都是 false |
| 17 | 过载冷却（G2，coco 定） | worker | **开启、1 分钟**。业主接受合规承诺之后，经管理 API（`PUT /api/v1/admin/settings/overload-cooldown`）设置，不直接写数据库。gateway 确认 0.2.31 上 1 分钟有效（开启时范围 1–120）；没有这条设置时 sub2api 用内置的开启、10 分钟，不是配置文件里的值。切换前 `check-models.sh` 检查设置行 `overload_cooldown_settings` 是开启、1 分钟，不是就失败 |

两步验证关闭的依据（读 v0.2.31 源码，eb78a33，`backend/`）：
- 管理员不能清除别人的两步验证：后台只把 TOTP 当作 step-up 门槛（`handler/admin/user_handler.go:298`、`355`），管理页面没有相关操作。唯一清除 TOTP 字段的代码是 `repository/user_repo.go:1671-1677` 的 `DisableTotp`，只有用户自己的关闭操作调用它（`service/totp_service.go:308-330`，路由 `server/routes/user.go:67`），而且要密码或邮箱验证码（`totp_service.go:153-166`），丢了设备的用户登录不进去，也就用不了。
- 没有恢复码；`backend/cmd` 里没有重置 TOTP 的命令（`jwtgen` 会绕过登录直接签发管理员 JWT，不能当恢复手段）。
- 登录时只在全局开关和用户自己的开关都为真时才要验证码（`handler/auth_handler.go:265`；设置键 `totp_enabled`，`service/domain_constants.go:300`）。`step_up_enabled`（`domain_constants.go:307`，默认关闭）是唯一的强制机制：开启后没开两步验证的管理员做导出、备份、S3 设置、提升管理员等操作会被 403（`server/middleware/step_up.go:113-156`）。
- 按行改库可以清除一个账号的两步验证（与 `DisableTotp` 等价：`totp_enabled=false`、`totp_enabled_at` 和 `totp_secret_encrypted` 置空），但这是生产库的手工写入，**没有预先授权**，需要时先报 coco。

`custom_menu_items` 和 connect-desktop 页面都不需要了，因为桌面改成了只粘贴 key（§16）。

## 15. 官网与操练场

- 官网（PR #46）、操练场（PR #48）和 web 的后续 PR #49、#51（测试）、#52（文档措辞）、#54（操练场把流里的错误当作失败，G4）、#55（操练场流缓冲上限、余额提示措辞）都已合入 main。**生产站点构建：用包含“只接受 Claude Code”改动（2026-12-24）的 main 或更新的提交**，不要用 c12875c，它的操练场还能用、文档里也没有原因说明。以下是 c12875c 当时的记录（Node 24，typecheck 通过，29/29 测试通过，17 个文件），产物上传到 `/var/www/fluxgate/`。这是切换前最后一次计划中的站点合并；PR #53 在切换当天合并，届时重新构建。#51–#55 不改部署说明和 nginx 要求。
- c12875c 在隔离栈上复验（2026-12-22，QA 前端 18091 和 WSL 生产 nginx 都换成这个构建，原地替换加平滑重载；和 5d2ccb0 相比只有 `playground.html` 和它的脚本变了）：切换路由表 174 个 URL 全部通过；`/`、各页面、`/login`、`/dashboard`、`/api/v1/keys`、`/oauth/desktop/authorize` 各有一个 CSP 和一个 nosniff；`compat-check.sh` 通过；无头浏览器检查各页面 0 个 CSP 违规、0 个控制台错误，官网页面不访问任何外部域名（`reports\verify-c12875c.txt`、`csp-check-c12875c.log`）。
- 生产用的是 443 的 `fluxgate-sub2api.conf`；18091 的 QA 前端只用于测试，同样带停用提示页和 401 规则，以免测试源给出错误页面。
- 所有 server 块 `absolute_redirect off`（跳转用相对地址，不会带出内部端口）；旧的 `/pricing` 和 `/pricing/*` 返回 404（QA 2026-12-22）。
- 2dc396c 在隔离 QA 前端（18091）复验：`curl -sI` 显示 `/`、各页面和 `/site/` 都带 CSP 和 nosniff；headless Chrome 的 CSP 违规和控制台错误都是 0。
- 安全响应头（安全复核 B1）：
  - CSP、Referrer-Policy 和 nosniff 放在共用 snippet `nginx/fluxgate-site-headers.conf` 里；
  - `= /`、各页面（home、models、docs、playground）和 `/site/` 都 include 它，`= /` 还要另写一次 `X-Fluxgate-Mode`；
  - deploy-check 会静态检查所有返回 HTML 的 location，也检查路由表里每个页面的响应头。
- **B1 修好并验证之前，`/` 不得切到新站。**
- 早先的隔离验证结果（main 560ff4b 的构建）：
  - 本分支的生产 nginx 文件（`fluxgate-sub2api.conf` 和 `pool.hardened.conf`）在真实 nginx 上运行，前面是 0.2.31 的隔离栈，用自签证书。切换路由表 172 个 URL 全部通过。
  - `curl -sI` 检查：`/`、`/home.html`、`/models.html`、`/docs.html`、`/playground.html` 和 `/site/` 资源都带完整 CSP 和 nosniff；`/` 带 `X-Fluxgate-Mode: sub2api`；`/api/v1/keys` 带 `Cache-Control: no-store`；http 返回 301。
  - QA 前端 18091 使用同样的 snippet。headless Chrome 检查：CSP 违规 0、页面错误 0，也没有外部请求。控制台里唯一的报错是模型广场返回 404，因为广场还没开启。
- 2026-12-24 起操练场页面只显示停用说明（分组只接受 Claude Code），页面地址和响应头保留。以下是停用前的要求，恢复操练场时仍适用：`playground` 在页面正则里，带同样的响应头，deploy-check 断言它的 CSP。`/v1/chat/completions` 经过共用代理 snippet，响应缓冲已关闭（`proxy_buffering off`），deploy-check 也会检查这一点。
- `/api/v1/keys` 的响应加了 `Cache-Control: no-store`（安全建议的改进项）。sub2api 在这里本来不发 Cache-Control，它自己的安全头照常透传。
- **Airwallex（隐私和安全项）：拦截**（coco 先定为不拦截，2026-12-22 改为拦截）：
  - 上游控制台把 `@airwallex/components-sdk` 打进了每个页面都会加载的 `vendor-misc` chunk，SDK 一加载就插入两个外部脚本：`static.airwallex.com/…/sdk-controller` 和 `checkout.airwallex.com/…/elements.bundle.min.js`。即使关闭支付也会加载，没有设置项能关掉。不改上游前端，由 nginx 的第二条 CSP 拦下。
  - **控制台的第二条 CSP（强制）**：nginx 在控制台的 `location /` 上加第二条 CSP：`script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; frame-src 'self'; connect-src 'self' wss://fluxgate.tech; img-src 'self' data: blob:; font-src 'self' data: https://fonts.gstatic.com; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'`。sub2api 自己的 nonce CSP 保留不动（它仍列着 Airwallex 等第三方域名），浏览器两条都执行，所以第三方脚本一律被拒。
    - 每次打开控制台页面，浏览器都会拒绝这两个 SDK 脚本。两条 CSP 都没有 `report-uri` 或 `report-to`（上游源码里也没有），拒绝只显示在浏览器自己的控制台里，不会发到 nginx 或应用，不会刷日志或告警。
    - 模拟测试（WSL 生产 nginx，用户登录，第三方请求一律中止）：拦下的只有这两个脚本，`/login`、`/dashboard`、`/keys`、`/usage`、`/model-plaza`、`/available-channels`、`/profile` 页面文字正常（`reports\csp2-enforce-user.json`；不加 CSP 的对照组 `csp2-none-user.json`）。`/dashboard` 文字数在对照组里也会变（数据加载时机），与 CSP 无关。QA 窗口结束后，在隔离栈上按支付关闭时用户能到的全部页面（含充值、订阅、订单和“联系开发者”提示）再测一遍：不白屏、导航不失效、没有一直加载的页面。
    - 管理后台不经过公网主机（公网主机上 `/api/v1/admin/` 是 404，管理域名一律 403）。管理员走 SSH 隧道到主机上只听 `127.0.0.1:18092` 的 nginx 入口（安全复核 29dff0a 第 1 项；单独的站点文件 `fluxgate-admin-tunnel.conf`，§18 第 0 步随 RUNBOOK §1 启用，所以第 1 步就能用，不等切站，安全复核 4600c35），它加同一条第二 CSP，只有 `connect-src` 换成 `ws://127.0.0.1:18092`、`img-src` 加上 `https://fluxgate.tech`（站点 logo 设置是公网主机上的绝对地址），所以管理页面同样拦下第三方脚本。直连端口 18090 只给健康检查和运维脚本用。
    - **开启在线支付或验证码之前，先改这条 CSP**（加上它们的域名，`connect-src` 目前只有本站）；每次升级 sub2api 之后重跑控制台 CSP 检查（RUNBOOK §5）。deploy-check 按整行断言这条 CSP，`compat-check.sh` 断言它里面没有 airwallex，管理域名上没有它，也不隐藏 sub2api 自己的 CSP。

## 16. 桌面客户端

- **业主 2026-12-24 决定提供新客户端**：安装包放在 `/client/`，用 `deploy/sub2api-cutover/scripts/publish-client.sh` 发布和撤下，官网只在 `/client/latest.json` 有效时显示入口（docs/SITE-DEPLOY.md「客户端下载」）。新客户端用用户自己的 API 密钥，内置 Claude Code，不用旧的桌面登录。安装包没有代码签名，Windows 可能提示「未知发布者」。它取代下面 2026-12-23 决定里“不提供客户端下载”的部分，关于旧客户端和 `/download/` 的内容不变。

- **业主 2026-12-23 决定砍掉客户端项目**（coco 转达，msg_1fbd9b55884b）：新系统不带客户端上线，官网不提供客户端下载；业主以后另做新客户端，所以任何文字都不写“以后不会有客户端”。**不发布 0.6.6**：安装包和 `SHA256SUMS.txt` 留在 F 盘原处，不删、不移、不上传。原来的 PR 37 发布流程、候选包和正式包的检查、0.6.6 安装说明全部作废（历史见 git 记录）。
- **下载**：`/download/` 和 `/downloads/` 下的每个路径都是 nginx 自己的 404（`fluxgate-static.conf`，`return 404`），不管主机上放着什么：不送出任何安装包（包括旧版本），不送出 `SHA256SUMS.txt`、`latest.json` 和工具清单（security 2026-12-23 第 2、3 条，QA 9.5）。主机上现有的旧安装包留在原处（不删数据），是否移走由业主决定（RUNBOOK §11）。`tools/deploy-check/download-check.sh` 在切换当天检查，deploy-check 用真实 nginx 和放在磁盘上的样例文件断言这些行为。
- **旧客户端的更新地址**（desktop 2026-12-23 答复）：0.6.3（r1–r3）构建时没有更新源，从不请求，点「检查更新」显示「检查更新失败」；0.6.4、0.6.5 候选包构建时关闭了更新。文档里的更新地址是 `https://fluxgate.tech/download/latest.json`，它和 `/download/` 下其他路径一样是 404，切换当天单独再查一次。用户自己用环境变量指向别的更新源，不在服务器的控制范围内。r3 的结论来自桌面仓库的文档，桌面没有解包核对。
- **旧客户端看到的提示**：旧客户端不经过更新源，它在切换后只访问同一域名下的 `/oauth/desktop/authorize`（在自己的登录窗口里打开）和 `/api/v1/desktop/*`。`/oauth/desktop/authorize` 返回静态停用提示页 `deploy/sub2api-cutover/compat/desktop-upgrade.html`，只写「此版本已停用，请到 fluxgate.tech 网页注册并领取 key 使用」，链接到 `https://fluxgate.tech/register`；没有脚本、没有令牌、没有 `fluxgate://`，不向任何人要密钥或令牌，也不提以后的客户端（security 2026-12-23 第 1、4 条）。对任何查询串都返回 200 `text/html; charset=utf-8`，不跳转、不代理；只发它自己的一个 CSP（用哈希允许页面里唯一的内联样式，样式和原来 web 交付的页面相同，哈希不变），加 nosniff、Referrer-Policy 和 `Cache-Control: no-store`。deploy-check 固定它的 sha256，`compat-check.sh` 在切换当天检查。
- 旧客户端的 `POST /api/v1/desktop/token` 返回 401 和 `{"error":"unauthorized"}`（精确匹配）：已登录的旧客户端收到 401 清掉会话、不再重试，回到登录后看到上面的提示页；收到 404 或 503 会每 60 秒重试。其余 `/api/v1/desktop/*` 返回 503。**提示页和 401 都是临时规则，切换日 + 30 天一起删除**（RUNBOOK §10 第 6 步）。
- 我们的服务器和 nginx 里没有把登录结果交给 `fluxgate://` 的页面或接口；旧的桌面登录在 new-api 里，切换后 new-api 停用。
- **已知风险（旧客户端）**：提示页在旧登录窗口里的样子只有源码证据，没有实测。
- 用户通知里的相关文字：“旧版 Fluxgate 桌面客户端也将停止使用，新版客户端上线后可在官网下载”（NOTICE-AND-REFUNDS.md；所有者 2026-12-23 晚决定新站提供新版客户端）。旧客户端的停用提示页不变，仍不提以后的客户端。

## 17. 上线底线

"QA" 表示已在隔离栈验证，"切换前" 表示是生产上的检查（只读命令，见 RUNBOOK §7）。

| # | 要求 | 本设计如何满足 | 验证 | 状态 |
| --- | --- | --- | --- | --- |
| 1 | 只开放 443 和 80（80 只做跳转），SSH 限制来源，PG、Redis、sub2api 只在本机 | compose 只发布 127.0.0.1:18090；PostgreSQL 和 Redis 没有发布端口（deploy-check 断言，凭据控制第 1 项） | 从**不在** allow-list 的来源：`nmap -Pn -p- <IPv4>` 和 `nmap -6 -Pn -p- <IPv6>`；主机 `ss -lntp`；导出安全组规则（安全复核 S6） | 切换前 |
| 2 | 强制 HTTPS | 现有 80 server 返回 301 | `curl -sI http://fluxgate.tech/` 返回 301；`openssl s_client -connect fluxgate.tech:443 -servername fluxgate.tech` 证书有效 | 切换前 |
| 3 | 管理端不对公网开放 | 公网主机上 `/api/v1/admin/` 返回 404；管理域名 `sub2api.fluxgate.tech` 在 nginx 的 443 server 里一律 `return 403;`，管理员只走 SSH 隧道（安全复核 S1） | 外部访问管理域名任意路径返回 403；`/api/v1/auth/login` 正常；deploy-check 断言 `return 403;` | 隔离真实 nginx 上 172 个网址通过（管理域名全部 403）；切换前再验 |
| 4 | 没有默认密钥，setup 关闭，注册默认关闭 | gen-env 生成 32 字节随机值；setup 安装后不再注册 | 6 个密钥都是 64 hex 且互不相同；弱口令返回 401；`/setup/install` 返回 404；注册返回 403 | QA 通过 |
| 5 | 密钥只在 0600 的 env 文件里 | `.env` 0600 root | `stat`；gitleaks 0；三个镜像的 `docker history` 都干净；Redis 密码不在进程参数里 | QA 通过 |
| 6 | 数据库角色不是超级用户，外部访问 5432 被拒 | initdb 创建 `sub2api` 角色和只读备份角色 `sub2api_backup` | 两个角色 `rolsuper=f`；备份角色不能写（QA：建表和改表都被拒）；主机上没有 5432 和 6379 | QA 通过 |
| 7 | 日志里没有密钥 | `fg_noquery` 日志格式，每个 server（包括 80 端口）都有自己的 `access_log ... fg_noquery`（安全复核 S2）；error_log 在 http 层和每个 server 都是 crit；API 查询串里的凭据在 server 层直接 400（§5） | 在 header、query、body、cookie 里放 canary，nginx、docker 和 app 日志 grep 都是 0；`compat-check.sh` 的金丝雀覆盖 400、413、OAuth 回调、`/reset-password`、强制 502；生产 nginx 再做一次 canary | QA 通过（QA 7.5 重测待做）；切换前再验 |
| 8 | 每天加密备份，私钥不在服务器上，恢复有记录 | §4：服务器只有公钥，工作站拉取密文，私钥带口令放在 `F:\owner-keys\`，第二份在密码管理器或 U 盘，每季度真私钥演练 | 备份和恢复演练（耗时、行数和比较结果）；工作站拉取日志；业主生成密钥 | **通过，附已知风险**：私钥和异机副本在同一台工作站，靠只有业主知道的口令来隔开 |
| 9 | 支付回调验签且幂等，只有管理员能改余额 | 支付不开启（`payment_enabled=false`，回调没有可处理的订单）；加余额只走管理员路由 | 普通用户调管理员加余额接口返回 401 或 403（等管理员解锁后测）；保持支付关闭 | 部分 |
| 10 | 镜像固定 | tag@digest | `docker compose config` 能看到 digest；deploy-check 会断言 | QA 通过 |

已知残留风险（记录，不阻塞上线）：

- SPA 页面的查询串：`/reset-password?token=…` 这类页面地址是合法的，不能拒绝（重置令牌可以接管账号）。它们经 `location /` 代理给 sub2api，访问日志不记查询串，error_log 是 crit，所以正常情况下不落盘；只有 crit 及以上的按请求消息仍会带上请求行。
- crit 及以上的按请求消息仍带请求行（例如打开的文件太多、写临时文件时磁盘满、静态目录里出现非普通文件 "is not a regular file"）。deploy-check 用测试用的 FIFO 触发过一次，确认会带上查询串。这类消息说明主机本身出了问题，error.log 是 0640 root:adm，随访问日志轮转，不外发。
- 透支上限（§12）。
- 旧客户端的停用提示页在旧登录窗口里的样子没有实测（§16）。
- Opus 5.5 和 Haiku 5.5 按官方价三折后比旧站贵：输入、输出、缓存读和 5 分钟缓存写入贵约 9.5%，1 小时缓存写入贵约 75%（旧站按 5 分钟写入价收）。其余可对照的模型全部更便宜（§11）。
- **流中途的余额不足不是合法 SSE**（上游行为，不打补丁）：流开始以后，Claude 路径把余额不足写成裸 JSON `{"error":{…,"type":"billing_error"}}`，没有 `data:` 前缀，也没有 `[DONE]`。客户端可能把它显示成连接断开。官网操练场的修复在 PR #54；桌面客户端同样要把它当作失败处理（与 §12 的 G4 同类）。
- **上游账号全部失败时只有断开**（上游行为，不打补丁；只从源码得出，未实测）：排队 ping 之后流已经开始，所有上游账号又都失败时，`handleCCFailoverExhausted` 直接返回，不写任何错误（`handler/gateway_handler_chat_completions.go`：0.2.26 源码第 426 行，0.2.31 第 651 行）。客户端只看到连接断开。
- **G4 的决定（coco，2026-12-22）**：排队以后余额不足，客户端可能只看到连接断开。不打补丁，留在 0.2.31（0.2.32 也没有修复）。`CONCURRENCY_PING_INTERVAL` 保持上游默认的 10 秒，不设成 0：compose 和 `.env.example` 都不设置它，deploy-check 断言它不存在或等于 10。
  - 2026-12-24 起操练场停用、OpenAI 兼容接口不开放：下面说明里“官网操练场”和“通过 Chat Completions 接口”两条不再适用，发布前删掉。
  - 给用户看的中文说明（gateway 的最终措辞，coco 转来，原样收录；证据：`F:\fluxgate-qa-tools\sub2api-fresh\G4-E2E.md`，原始 SSE 在 `evidence\g4\`；桌面端那一条的依据是 `F:\workbench\fluxgate-reports\sub2api-initial-config\G4-STREAM-ERRORS.md` 最后一节）。<!-- 桌面端那一条（coco 决定，gateway 措辞，2026-12-22；依据：gateway 的 G4-STREAM-ERRORS.md 最后一节）：快速对话的修复（桌面 PR 39）已合入 fluxgate_agent main 的 d1f0164，所以原来的最后一句「快速对话目前可能显示空白或不完整的回复且不提示原因（修复中）。」已删掉（coco，2026-12-22）。这一条只在发布的桌面构建包含 d1f0164 时成立：RUNBOOK §10 第 1 步核对；不包含时把这句加回去。“约 12 次”来自对引擎 2.1.337 的静态阅读，未经实测。 -->

    ```text
    已知差异：余额不足时，部分工具可能只显示「连接断开」

    什么时候会遇到：一个账户同时发出的请求超过并发上限（默认 3 个）时，多出来的请求会先排队。如果排队期间余额已经被前面的请求用完，这个请求会被拒绝。此时：
    - Claude Code：会正常提示「API Error: 403 insufficient balance」（已在 2.1.354 版本实测）。
    - 官网操练场：会正常提示余额不足。
    - 通过 Chat Completions 接口（OpenAI 兼容方式）调用的其他工具：只会显示连接断开或请求中断，看不到原因。
    - Fluxgate 桌面端：工作台对话在余额不足时会正常提示，不重复扣费；上游故障时会由内置的 Claude Code 引擎自动重发，最多约 12 次请求，有上限，其中已经产生部分回复后才中断的每次请求都会按已产生的用量单独计费。
    - 另外，网关在回复已经开始后，如果所有上游线路都失败，部分工具也可能只显示连接断开或空白回复。

    怎么办：遇到没有原因的连接中断或空白回复，先登录网页控制台查看余额。余额不足时请联系管理员充值（本站暂不支持在线支付）；余额充足时稍后重试即可。被拒绝的请求不产生费用。

    原因：这是上游 sub2api v0.2.31 的已知行为，最新版 v0.2.32 也未修复。为便于长期维护，我们不修改上游代码，上游修复后随版本升级解决。
    ```

改进待办（不阻塞上线）：

- Turnstile 人机验证（coco：上线后再做）。登录限速已做：`/api/v1/auth/login` 每个地址每分钟 5 次、突发 5，超过返回 429（`fg_login`，compat-check 实测），429 数量由 `ops/monitor.sh` 告警；
- 管理员 TOTP；
- HSTS（控制台的第二条 CSP 已启用，见 §15）；
- 日志保留期；
- 依赖漏洞扫描；
- 每个运维人员一把 SSH key；
- 安全复核 PR #50 的改进项（不阻塞，2026-12-22）：
  - CSP 断言按整行比较，并覆盖 alias；
  - 封掉 0.2.31 新增的 `/files` 路径；
  - 清除客户端自带的 `CF-Connecting-IP` 头（在 proxy snippet 里去掉；安全复核 PR 50 第 8 项再次列出）；
  - 注册已开启：邮箱验证或验证码作为可选项交 coco 决定，不自行开启；
  - `gen-env.sh` 加邮件参数。
- 把 `src/sub2api` 刷新到上游 v0.2.31 标签（单独的 PR），让参考源码和生产版本一致。
- 工作台工具下载加固（固定哈希、只用官方地址），负责人：desktop。做完后再发布 `tool-versions.json`，用 `REQUIRE_TOOLS=1 TOOLS_SHA=1` 检查。
- IPv6 按 /64 限速（现在按单个地址，一个 /64 里换地址可以绕开 `fg_login` 和 `fg_auth`）。

## 18. 发布顺序与时序

**未取得所有者明确切换确认，自第 0 步起禁止对正式服务器操作，不删数据、不停旧服务。**

切换确认单（所有者确认切换时一起确认）附 [NOTICE-AND-REFUNDS.md](NOTICE-AND-REFUNDS.md)：T = 美东时间 2026 年 12 月 24 日（所有者 2026-12-23 确认）、切换前一晚的邮件和旧控制台置顶（所有者批准缩短为提前一天）、D = T 加 21 天（美东时间 2027 年 1 月 14 日）、T 加 30 天前核对完、经办人为所有者本人、按原金额补、测试账号不补；注册入口为 https://fluxgate.tech/register （新站上线后生效），补余额由用户通过与客户端充值弹窗相同的“联系开发者”微信向所有者本人申请。

| 步骤 | 内容 | 前提 |
| --- | --- | --- |
| 0 | 业主生成备份密钥并交出公钥（OWNER-GUIDE）；合并本 PR；在生产机部署新栈（RUNBOOK §1）；首次备份；设置工作站的定时拉取 | 业主同意 |
| 1 | 业主本人接受合规承诺、改管理员密码、录入上游账号、给 worker 建管理密钥；worker 用 `ops/admin-config.sh` 完成 §14 其余配置；业主撤销密钥（RUNBOOK §1“第 1 步”） | 业主本人；worker |
| 2 | 跑余额测试和计费核对（隔离栈），以及 §17 的切换前检查 | 1 |
| 3 | **11 次真实上游调用检查**（§11，11 个模型各用真的 Claude Code 发 1 次），全部通过（Opus 5.6、Sonnet 5.6 失败时去掉该模型，不阻塞，§11）；再经 nginx 用 Claude Code 做 1 次长的流式回复，各行陆续到达、不是最后一次性到达才算通过（RUNBOOK §7）；`client-check.sh` 通过。**不通过就不能上线** | 1、2 |
| 4 | 官网和操练场：从包含“只接受 Claude Code”改动的 main 构建并上传（不用 c12875c；PR #53 当天合并后重新构建） | B1 已在真实 nginx 上验证 |
| 5 | 网关配置（nginx 站点文件和 snippet，`nginx -t`） | 4 |
| 6 | 旧下载地址关闭（业主 2026-12-23）；新客户端另行发布到 `/client/`（§16）：`/download/` 和 `/downloads/` 随步骤 5 的 nginx 文件一律 404；旧客户端停用提示页随步骤 5 放好（RUNBOOK §10 第 0 步） | 和步骤 5 同时生效 |
| 7 | DNS/nginx 切流量 | 3 通过；**阶段 4，等通知** |
| 7a | 切换当天的阻塞项：QA 9.1、9.4、9.5（旧下载地址关闭）、9.6，以及业主本人的 1.7 网页验收（RUNBOOK §10 第 2–4 步，OWNER-GUIDE C） | 7 |
| 8 | 停止 new-api 和 S-old，保留 30 天，之后按 §8 停用；清理另行确认 | 业主确认 |

## 19. 决定记录

**业主本人的话或操作**（只有这几条）：

- 之前的部署可以推倒；新部署从头开始，要容易维护。
- 老用户不带入新系统，按全新部署；告知和人工补余额的安排（2026-12-22，经 coco 转达；§10，NOTICE-AND-REFUNDS.md）。
- 业主本人在隔离栈上接受了 sub2api 的管理员合规承诺（2026-12-22，v2026.06.10）。
- 客户端去掉媒体创作功能。（历史，已被 2026-12-23 砍掉客户端项目取代。）
- **上线加卖 Opus 5.6 和 Sonnet 5.6**：2026-12-23（coco 转达，coco 第 168 项），上架模型从 9 个变为 11 个，同样按官方美元价和分组倍率 0.3（§11）。
- **下架 Sonnet 4.5**：2026-12-24 业主同意。Anthropic 在 2026-11-30 停用了它，上架模型从 11 个变为 10 个（§11）。
- **上架 Fable 5.2**：2026-12-24 业主决定，上架模型从 10 个变为 11 个，用官方价 $8 / $40 和分组倍率 0.3（§11）。
- **提供新客户端**：2026-12-24，放在 `/client/`，单独发布（§16），取代下一条里“不提供客户端下载”的部分。
- **砍掉客户端项目**：2026-12-23，新系统不带客户端上线，官网不提供客户端下载，业主以后另做新客户端（coco 转达，msg_1fbd9b55884b；§16）。
- 客户端的充值按钮弹出提示，请用户通过微信联系开发者。
- 价格跟随官网模型广场，在网页后台管理；用量记录并列显示官方美元价和折后金额。
- 客户端里的个人 API key 可以在其他工具里使用，退出登录后仍然有效，可以在网页上查看和复制。
- 分组倍率交给 coco 决定：2026-12-22 业主在 fluxgate 群里回复 coco 的两个待定问题，原话“不知道啊 你做决定”（群消息 41cf3f27）。业主没有选数字。（历史，已被下一条取代。）
- **分组倍率三折**：2026-12-22 业主在 fluxgate 群里说“然后定价全部按美元换人民币 然后三折 比如 10美元就是15人民币 三折写清楚”（群消息 560f5e93）。coco 把“三折”理解为分组倍率 0.3（官方美元价 × 0.3），写在 `ops/owner-decisions.env`。例子里的 15 元和三折对不上，coco 问了业主，答案见下一条；它不影响倍率。
- **人民币汇率 7**：2026-12-23 业主选约 7 元人民币每美元（coco 第 150 项），coco 定为正好 7。1 美元额度 = 7 元；模型的人民币价 = 官方美元价 × 0.3 × 7，即官方价 × 2.1。唯一来源是官网 `site/src/lib/price.ts` 的 `CNY_PER_USD = 7`（main，PR 66）；其他地方写人民币价都按它算，汇率改了以它为准。

**分组倍率 0.275 由 coco 定**（历史：2026-12-22 依据业主“你做决定”那一条；同一天被业主本人定的三折 0.3 取代）：实收 = 官方美元价 × 0.275。理由：这是业主现在给最新、用得最多的 Opus 5.5 和 Haiku 5.5 的折扣；隔离栈计费核对用的就是这个值；它只是一个后台设置，业主可以随时改（改了要同时提交一行 `ops/owner-decisions.env`，OWNER-GUIDE）。

**coco 决定**（依据业主上面第一条，coco 做出决定，已告知业主，业主没有反对；2026-12-22）：

| 事项 | 决定 |
| --- | --- |
| 余额为负 | 接受上游语义，不打补丁；预留用上游默认值，在途预留和无法定价即拒绝开启，并发 3；每天负余额告警，按 RUNBOOK §8 处理（§12） |
| 令牌有效期 | 访问令牌 15 分钟，刷新令牌 7 天；固定的 TOTP 密钥是启动条件（§1、RUNBOOK §7）。隔离栈实测（2026-12-22，按 71c0eb3 的 compose 重建应用后）：登录返回 `expires_in=900`，旧访问令牌第 16 分钟在 `/api/v1/auth/me` 上是 401；开着的浏览器标签在约 13 分钟时自己刷新，16 分钟后仍是登录状态，页内跳转和刷新页面都正常（`reports\jwt-live.log`） |
| 售价 | 11 个模型按官方美元价上架（Fable 5.2 用程序自带的官方价 $8 / $40，不设价卡；Sonnet 5、Opus 5.6、Sonnet 5.6 用分组价卡加官方价文件；新模型的 ID 和价格按 gateway 给的值）；Mythos 5.2、Opus 5、Sonnet 5.5、Sonnet 4.6 不上架；Sonnet 4.5 已被官方停用，2026-12-24 下架；价目表在上线前交给业主（§11；切换时间由所有者定，见 §18） |
| 注册 | 开启，和现网一样；新用户余额为 0 |
| 告警 | 发到 release bot 的 Orca webhook，由协调人转发（§5） |
| 备份异机副本和私钥 | 都放在业主工作站 F:；私钥带口令，第二份在密码管理器或 U 盘；每季度演练（§4）；第 8 项为通过，附已知风险 |
| 新模型在真实上游失败 | 2026-12-23（coco 第 168 项）：切换当天 Opus 5.6 或 Sonnet 5.6 在真实上游账号上失败，就把这个模型留在白名单外，其余模型照常上线，不阻塞切换；报告 coco，由 coco 告诉业主（§11，RUNBOOK §7） |
| 旧栈保留 | 停机后保留 30 天，到期后的清理另行确认 |
| 桌面 | 新客户端单独发布到 `/client/`（业主 2026-12-24，§16）；此前 coco 定的“只保存 key”作废 |
| 每次请求的用量 | 在网页 `/usage` 查看 |
| Airwallex | coco 先定为不拦截，后来 coco 改为拦截：nginx 第二条 CSP 拦下，不改上游前端（§15） |
| 两步验证 | 首发关闭（`totp_enabled` 和 `step_up_enabled` 都是 false），原因见 §14 第 16 项。经过：2026-12-22 coco 先决定两步验证作为用户可选项开启，前提是用户自助恢复和管理员被锁后的恢复都经过测试；同一天稍后 coco 撤回了这个决定，改为首发关闭，因为源码审查发现 sub2api 0.2.31 没有恢复码，也没有管理员重置。后一个决定取代前一个。已在群里告知业主，业主没有反对；这不是业主的决定 |
| 应用内工具下载、安装包签名 | 应用内工具下载不提供；新客户端的安装包没有签名（§16） |

仍待业主（coco 在问）：

| 事项 | 选项 |
| --- | --- |
| 切换时间 | 所有者在新系统验收后定，注明时区（2026-12-22 决定，§18） |

其他待办（不是业主的决定）：

| 事项 | 说明 |
| --- | --- |
| 合规承诺 | 业主本人的操作：生产新栈切换时由业主本人再接受一次；12-08 在 S-old 上的那次是否属于业主本人，coco 在问 |
| 分组「内测」 | 隔离栈上原样保留；用途待 coco 说明 |
| 云盘加密 | 切换前在云控制台只读查看系统盘、数据盘和快照是否加密；没加密就记在这里由 coco 决定（凭据控制第 3 项）。release 不在生产上做任何改动 |

## 20. deploy/sub2api-cutover 目录

- 这个目录里的 nginx 文件**继续使用**：新栈和旧方案的 T 一样在 127.0.0.1:18090。§15 和 §17 的要求就是在这些文件里实现的，由 deploy-check 检查。
- `deploy/nginx/*` 记录的是当前线上的 new-api 站点，也是回退目标，切换前不改。它们和 `ROUTES.md`、`BASELINE.md`、`baseline/live-files.sha256` 中关于旧站的记录，都随 new-api 一起下线。
- 旧切换方案（README 的切流手册、`scripts/`、`drill/`、`sql/`、`target/`，以及搁置的 PR #45 的增补）：所有者于 2026-12-22 决定全新部署，这些仅为历史记录，不在新部署流程内。回退不把新系统账务写入旧网关；人工补余额只发到合格用户的新账号。本目录 README 开头有指向本文的说明。
- 是否删除，要业主确认，在以后单独的 PR 里做。本次不删除任何内容。
