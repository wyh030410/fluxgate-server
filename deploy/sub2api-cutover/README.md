# sub2api 切流手册（new-api → sub2api 单网关）

范围：fluxgate.tech 网站和网关。不含桌面端打包。
- 本目录归 release：切流和回滚脚本、nginx 候选配置、对账 SQL、演练。
- sub2api 本身的实现、导入工具和反向追平工具归 gateway（PR #35 及后续），本目录只钉它们的提交号和 sha256。

| 文件 | 内容 |
|---|---|
| [BASELINE.md](BASELINE.md) | 现网基线：镜像 digest、nginx 和页面 hash、home.html / fg-auth.js 差异、0.2.26 与 0.2.25 |
| [ROUTES.md](ROUTES.md) | 旧网址路由归属表，与 web 盘点 22bdfb3、gateway routes.json 38e13c8 的对照 |
| [REHEARSAL.md](REHEARSAL.md) | 备份恢复演练和切流 / 回滚演练记录 |
| `scripts/` | `cutover.sh`（分阶段）、`drain-proof.sh`、`backup-db.sh`、`restore-drill.sh`、`reconcile.sh`、`rollback.sh`、`switch-site.sh`、`lib.sh` |
| `nginx/` | 候选 nginx：`fluxgate-sub2api.conf`（切流后）、`fluxgate-maintenance.conf`（冻结）、`pool.hardened.conf` / `pool.maintenance.conf`（管理域名）、`fluxgate-limits.conf`（conf.d：无查询串日志格式、限流区）、snippets |
| `sql/` | 只输出计数和合计的对账 SQL，不输出行和个人信息 |
| `drill/` | 本地隔离演练（compose、种子数据、`run-drill.sh`、脱敏证据） |
| `PINS.env.example` | 发布时钉死的提交号、镜像、导入工具 hash、阻塞闸门 |
| `baseline/live-files.sha256` | 现网 nginx 和静态文件 hash，preflight 时复核 |
| `artifacts.sha256` | 本目录候选文件的 hash，preflight 时复核；`tools/deploy-check/check.sh` 也会检查 |
| `backup-pubkey.asc` | 备份加密**公钥**（私钥不在服务器上） |

## §0 能否开工（go / no-go）与所有者停止点

**阶段 4（生产切流）只在协调者明确通知后执行。** 通知的前提：
- sub2api 完整候选已通过 coco、QA 和安全验收
- 数据对账已通过
- §6 的阻塞闸门全部关闭

以下任一项不满足就不开工：

1. `PINS.env` 每一项都已填写，并且对应已审阅的提交号和 sha256（§1）。
2. 基线复核无漂移（§3）。
3. §6 的 `GATE_*` 全部为 `closed`，每一项注明证据。
4. 窗口前 24 小时内做过一次备份和恢复演练，计数一致（§8）。
5. 回滚窗口内值守的人和时长已确定（所有者）。

所有者停止点（遇到就停下，报给协调者，不自行决定）：
- 对账不一致
- 封存差异超出 `quota_data`
- 回滚脚本以退出码 3 拒绝
- 任何 5xx 在开放后持续超过 5 分钟
- 发现真实扣费或支付回调落在冻结期内

## §1 钉死的制品

| 制品 | 钉法 | 当前值 |
|---|---|---|
| 网站静态文件 | 提交号 + `SHA256SUMS` | `ca0cb5a`（PR #30），已于 2026-12-21T12:12:45Z 上线，线上 hash 与制品一致 |
| 本目录 | `PIN_CUTOVER_COMMIT` + `artifacts.sha256` | 本 PR 合入后的提交 |
| sub2api 候选 | `PIN_SUB2API_CANDIDATE_DIGEST` | 待 gateway 交付和验收 |
| 导入工具 | `PIN_IMPORTER_PATH` + `PIN_IMPORTER_SHA256` | 待 gateway 交付 |
| 现网镜像 | `PIN_NEWAPI_IMAGE_ID` / `PIN_SUB2API_IMAGE_ID` | 见 BASELINE.md §1 |

不引入任何视觉改版分支。发布前确认 main 上没有，如果有，停下并报告。

## §2 身份与权限

- 所有脚本都以 `ubuntu`（非 root）在主机上运行，需要提权的命令统一走 `sudo -n`（`lib.sh` 的 `SUDO`）。共用发布锁 `/home/ubuntu/staging/fluxgate-new-api-release.lock`，同一时刻只有一个发布在跑。
- 导入工具在主机上以一次性容器运行：
  - 读：new-api 库用**只读**角色，读的是封存后的库。
  - 写：sub2api 库用**仅限导入表**的角色。
  - 不在主机上编译，只传 gateway 构建好、钉了 hash 的产物。
- 生产主机只有 2 核、3.8 GB 内存、没有交换分区。dump 用 `nice -n19` 和 `ionice -c3`，不在高峰做。

## §3 基线复核

`cutover.sh preflight` 自动复核以下内容，出现漂移就**暂停发布**：
- 两个容器的 image ID 等于 `PINS.env`
- `baseline/live-files.sha256` 全部匹配（nginx 站点、snippet、nginx.conf、`/var/www/fluxgate` 全部文件）
- `artifacts.sha256` 全部匹配

人工复核：
- **0.2.26 / 0.2.25**：现网 sub2api 是 0.2.26（`9494105`），PR #35 基于 0.2.25。gateway 必须说明候选与 0.2.26 的差异（迁移、配置项、默认值），QA 在 0.2.26 的数据快照上验证。
- **home.html / fg-auth.js**：现网版本不在仓库里（BASELINE.md §3）。web 的新版本以现网为底，保留 `//` open-redirect 防护。
- 切流前在主机上再做一次 `sha256sum -c baseline/live-files.sha256`。任何人改过的文件都要先说明来由，再重做基线。

## §4 写入权交接、基线复核、回滚追平

gateway 定的三道闸门。每一条都要演练，演练记录见 REHEARSAL.md。

### §4.1 写入权交接（① 单一写入方）

- **切流前，new-api 是唯一写入方。** sub2api 在开放前不得接受业务写入：注册关闭、支付渠道 0、有效优惠码 0（preflight 检查）。只有导入工具可以写。
- **冻结**（`cutover.sh freeze`）：fluxgate.tech 和管理域名都切到维护配置。
  - 全部入口返回 503，带 `Retry-After: 600` 和 `X-Fluxgate-Mode: maintenance`。
  - 付费入口和支付回调返回**可重试**的 503，**不返回 404**。支付方按其重试约定重发，开放后由 sub2api 处理。现网 new-api 支付渠道为 0、充值记录为 0。如所有者确认有渠道在用，必须先选定回调持久化方案再冻结。
- **排空与刷盘证明**（`cutover.sh drain` → `drain-proof.sh`）：
  1. 确认维护模式已生效。
  2. HTTP 排空：new-api 容器内到 3000 端口的 ESTABLISHED 连接为 0。
  3. 批量刷盘证明，满足其一：排空之后出现一对 `batch update started` / `batch update finished`；或排空之后静默 2×间隔+2 秒，且没有未完成的 started。
  4. 取两次水位，必须完全相同。
  5. 封存：`docker update --restart=no` 后 `docker stop -t 30`。
  6. 停止后再取一次水位 `newapi-sealed.txt`。与停止前的差异**只允许 `quota_data`**。
  - **改配置、固定 sleep、kill 都不算刷盘**。演练实验 B 证明：停容器会丢掉最后一个周期的扣费（30000 quota）。
- **开放条件**：以下全部为真才执行 `cutover.sh open`。在此之前付费入口一律返回可重试的维护错误。
  - 导入完成
  - 按用户对账通过（gateway 的 reconcile）
  - 总量交叉核对通过（`reconcile.sh`）
  - 旧写入方已封存
- 有剩余额度、仍然有效的**有限额 key** 如果不能等价迁移，就推迟切流（`GATE_LIMITED_KEYS`）。现网 36 个 key 全部是 `unlimited_quota=true`，有限额 key 为 0，但开窗时要复查。

### §4.2 基线复核（② 漂移即暂停）

见 §3。镜像 digest、nginx 配置、页面 hash 在 preflight 和 open 前各复核一次。

### §4.3 回滚追平（③）

- **新侧第一次业务写入之前**：可以直接回滚（§5.1）。
- **之后**：不得从备份覆盖。只能把增量按**稳定事件 ID 去重**回放到 new-api。反向追平工具由 gateway 提供。
- **反向追平工具未就绪是切流的阻塞项**（`GATE_REVERSE_TOOL`）。
- 占位（gateway 交付后补全）：工具提交号和 sha256；事件 ID 规则；回放顺序；幂等证明；演练记录。

### §4.4 支付和 OAuth 回调

| 回调 | 现网 | 冻结期间 | 切流后 | 回滚 |
|---|---|---|---|---|
| 6 个 new-api 支付回调（ROUTES #24） | new-api，渠道 0 | 503 可重试 | 503 可重试（`fluxgate-retired.conf`）；sub2api 支付渠道保持 0 直到所有者启用 | 切回 new-api 配置即恢复 |
| Google OIDC `/oauth/oidc` | new-api，1 个用户绑定 | 503 | `/oauth/*` 302 到 `/login`；sub2api 回调为 `/api/v1/auth/oauth/*/callback` | 回滚前把 Google 控制台的回调地址恢复为旧值（两个地址可以同时登记，**建议窗口前就把新地址加上、旧地址保留**，回滚无需改控制台） |
| 桌面 `/oauth/desktop/authorize` | new-api | 503 | 503 `pending_contract`，直到 `GATE_DESKTOP` 关闭 | 切回即恢复 |

Google 控制台的改动由所有者操作（需要登录），release 不做。

## §5 回滚

`scripts/rollback.sh` 会把两个站点切到维护配置，然后按 sub2api 有没有业务写入分两种情况处理。

### §5.1 直接回滚（sub2api 没有业务写入）

1. 用开放水位 `sub2api-open-watermark.txt` 比对 21 张业务表（users、api_keys、usage_logs、计费、支付、订阅、兑换、身份、幂等等）的计数和合计。**不一致就以退出码 3 拒绝，站点保持维护。**
2. 恢复 new-api：`restart=always`，启动，等健康。
3. 比对 users / tokens / logs / top_ups 与 `newapi-sealed.txt`，不一致就终止。
4. 切回 `fluxgate.pre-cutover` 和 `pool.pre-cutover`。

演练 D（允许）和 E（拒绝）均通过。

### §5.2 已有新侧写入

脚本会停在维护模式。此后二选一，所有者决定：
- 用 gateway 的反向追平工具回放增量（§4.3）
- 向前修复 sub2api

**不从备份覆盖。**

### §5.3 对账

- **按用户对账**由 gateway 基于导入工具的输出完成：每个用户的余额、key 数、key 状态、过期时间、分组。
- **发布侧交叉核对**用 `reconcile.sh`：
  - 导入用户数 = new-api 有效用户数
  - 有效 key 数相同
  - 余额：Σ`balance` 新增量（扣掉现有管理员余额）= Σ`quota` / 500000（$1 = 500000 quota，四舍五入远离零）
  - 无负余额
- 两者都只报计数和合计，不报明细。

## §6 阻塞闸门（`PINS.env` 的 `GATE_*`）

| 闸门 | 负责 | 现状 |
|---|---|---|
| `GATE_IMPORTER` | gateway | 未就绪：4a49b0a / 38e13c8 只有预检转换器。它要求邮箱，29 个用户里 28 个没有邮箱；不迁余额和密码；4a49b0a 不处理 `deleted_at` |
| `GATE_REVERSE_TOOL` | gateway | 未就绪 |
| `GATE_DESKTOP` | gateway + 桌面 | 桌面登录全部端点在 sub2api 上尚无实现 |
| `GATE_PUBLIC_PRICING` | gateway + web | `/api/pricing`、`/api/status` 无契约 |
| `GATE_WEB_AUTH` | web | 首页 / fg-auth 改接 sub2api 未交付 |
| `GATE_PRICE_POLICY` | 所有者 | opus-5、sonnet-5、sonnet-5-5、mythos-5-2、sonnet-4-6 在 new-api 没有价格配置，现在走默认倍率 37.5；sub2api 侧的价格政策待定 |
| `GATE_LIMITED_KEYS` | gateway | 当前有限额 key 为 0，开窗时复查 |

## §7 切流步骤（阶段 4，仅在通知后）

在主机的 staging 目录（`/home/ubuntu/staging/sub2api-cutover/`）进行。传入的只有本目录的已审阅制品和 gateway 的制品。
- 状态目录：`$STATE_DIR`
- 发布日志：`$STATE_DIR/release.log`

| 步 | 命令 | 判定 |
|---|---|---|
| 0 | 复制 `PINS.env`；`sha256sum -c artifacts.sha256`；在 conf.d 安装 `fluxgate-limits.conf`；把 snippets 和 `sites-available/fluxgate.{maintenance,sub2api,pre-cutover}`、`pool.{maintenance,hardened,pre-cutover}` 放好（pre-cutover 是当前文件的副本）；`nginx -t` | 通过 |
| 1 | `cutover.sh preflight` | 镜像、文件、制品无漂移；闸门全部关闭；sub2api 无支付渠道和优惠码；`.env` 密钥齐全且 URL allowlist 开启 |
| 2 | `cutover.sh freeze` | `X-Fluxgate-Mode: maintenance` |
| 3 | `cutover.sh drain` | 刷盘证明成立，两次水位一致，封存差异只有 `quota_data` |
| 4 | `cutover.sh backup` | 两库 `consistent=yes`，MANIFEST 已写 |
| 5 | `cutover.sh import` | gateway 导入工具 hash 匹配，退出码 0 |
| 6 | `cutover.sh verify` + gateway 按用户对账 | 全部一致；否则停在维护，走 §5.1 |
| 7 | `cutover.sh open` | 写开放水位；`X-Fluxgate-Mode: sub2api` |
| 8 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech --resolve fluxgate.tech:443:127.0.0.1` | 47/47 |
| 9 | §11 冒烟、§12 网站检查 | 全部通过 |

**new-api 退役**分阶段进行：
1. 窗口内只做封存：`restart=no`、已停止。镜像、卷、`.env`、postgres 容器**全部保留**，直到回滚窗口结束。
2. 窗口结束、所有者确认后，再停 new-api 的 postgres 和 redis。
3. 删除需要所有者另行决定。备份不删。

## §8 备份

| 项 | 规则 |
|---|---|
| 位置 | `/home/ubuntu/backups/pre-sub2api-<label>.XXXX/`（`mktemp` 生成），在 web 目录和 compose 目录之外 |
| 权限 | 目录 0700，文件 0600，属主 ubuntu |
| 加密 | gpg，加密给 `PIN_BACKUP_KEY_FPR`（公钥 `backup-pubkey.asc`），使用临时 GNUPGHOME；明文从不落盘 |
| 一致性 | `--serializable-deferrable`，dump 前后业务计数逐行相同 |
| 证据 | MANIFEST：UTC 时间、大小、密文和明文 sha256、指纹、一致性 |
| 恢复演练 | 只在 F: 盘：`restore-drill.sh`，`--internal` 网络、无端口，计数必须完全相同 |
| 保留 | 建议保留到回滚窗口结束后 30 天，**所有者决定** |
| 销毁 | 到期后由所有者批准：主机副本 `shred -u`，F: 副本删除，在发布日志记一行（文件名、sha256、时间、批准人）。本任务**不删除任何备份** |

已完成的一次（r1）：`/home/ubuntu/backups/pre-sub2api-r1.J1epCdVp/`，数据见 REHEARSAL.md §1。

## §9 需要所有者决定的事项

1. `/home/ubuntu/backups/` 下的两个 0664 文件（`test-users-*.csv`、`options-pre-oidc-*.sql`）：是否 chmod 0600。**未改动。**
2. docker 日志轮转（现在没有）。sub2api 日志里还有一次性管理员密码，需要决定是否轮换密码、是否清理日志。
3. 备份保留期和销毁时间。
4. 管理域名是否加 IP 白名单（`pool.hardened.conf` 已预留 include）。
5. 价格政策（`GATE_PRICE_POLICY`）。现网页面显示的「比官方贵」百分比（opus-5 为 1541.5%）也请确认。
6. PR #11 的去留。
7. 测试账号和真实扣费验证用哪个账号、多少额度。
8. sub2api 自带 CSP 放行的第三方脚本域（cloudflare、alicdn、腾讯验证码、stripe、airwallex）：是否收紧（gateway 改）。
9. `promo_code_enabled=true`（现有优惠码 0 个）：是否关闭。
10. 切流后是否开放注册（现为关闭）。
11. Google 控制台回调地址的增改（§4.4）。
12. 遗留容器 `no11-wallet-66b2` 的处理。

## §10 现有 sub2api 实例（127.0.0.1:8080）

- 现状：现网 sub2api 有 1 个管理员用户和 1 个 key（new-api 渠道用的）。`usage_logs` 485 条，全部是经 new-api 转发的调用。管理员余额是一个大的占位值（Σ 1,000,994.63）。
- 两种导入目标（gateway 和所有者决定，release 两种都能执行）：

| 方案 | 好处 | 风险与对策 |
|---|---|---|
| A. 导入现网 sub2api 库（推荐） | 上游账号、分组、价格配置不用重建；没有第二套实例要维护 | 导入后的 key 立刻在 sub2api 生效，而管理域名的 `/v1` 现在对外开放，会形成两个网关同时在线。对策：**只在 new-api 封存后、两个域名都在维护时导入**（§7 第 3–5 步顺序保证）。管理员余额和用量会混进对账，`reconcile.sh` 扣掉导入前的现有余额。切流后吊销 new-api 渠道用的那个 key |
| B. 新建实例 | 数据干净 | 上游账号要重新配置（OAuth 令牌要重新授权）；资源翻倍（2 核 3.8 GB）；要多一套备份和回滚 |

- 不论哪种方案：
  - 切流后管理域名使用 `pool.hardened.conf`（`/v1` 返回 404，登录和管理接口限流）。
  - `.env` 补齐 `ADMIN_EMAIL` / `ADMIN_PASSWORD`，开启 URL allowlist（preflight 检查）。

## §11 冒烟清单

**允许**（用所有者指定的测试账号；真实扣费需要所有者批准）：
- 登录、退出
- 查看余额和用量
- 创建、删除 key
- `/v1/models`
- 一次最小的 `/v1/messages` 调用（核对扣费 = 价格 × token）
- `/v1beta` 列表

**禁止**：
- 充值、支付
- 兑换码
- 修改其他用户
- 管理端批量操作
- 压测

`cutover-urls.sh` 还会核对 47 条网址：旧接口 404、待定接口 503、支付回调 503、跳转目标。

## §12 网站检查（web/ 迁到 sub2api 之后）

- 静态页 `/`、`/models.html`、`/docs.html`：200，sha256 等于钉死的制品。
- `/plaza/*`、`/brand/*`、`/download/*`：200 或 206，安装包 sha256 等于 `SHA256SUMS.txt`。
- 首页不再请求 `/api/status`、`/api/user/*`。gate 和 fg-auth 要等 `GATE_WEB_AUTH` 关闭后才切到新版本（ROUTES #1）。
- 无头浏览器打开 `/`、`/models.html`、`/login`：控制台无 CSP 报错，模型数与价格接口一致。
- 访问日志里没有查询串。

## §13 安全验收清单 1–11 对照

| # | 项 | 覆盖 | 证据 |
|---|---|---|---|
| 1 | 手册与演练记录 | 本文件 + REHEARSAL.md | 第 8 轮全部通过 |
| 2 | 加密备份、0600、位置、保留与销毁、证据 | §8，`backup-db.sh` | r1 MANIFEST；保留期**待所有者** |
| 3 | 新 nginx：不代理 3000、网址清单断言、日志无查询串、`limit_req`、CSP、扩展 deploy-check | `nginx/*`，`tools/deploy-check/check.sh`（静态断言 + 4 种组合 `nginx -t`），`cutover-urls.sh` | 演练 C、F、G、G2、H；deploy-check 反向测试（3 个注入错误都被拦下）。CSP 由 sub2api 下发，第三方域待定（§9-8） |
| 4 | compose 密钥必填、URL allowlist 开启 | preflight 第 5 步检查现网 `.env`（只记长度）；演练 compose 全部 `${X:?}` | `deploy/sub2api/docker-compose.yml` 仍是 `:-`，属 gateway PR，**需 gateway 改为 `:?` 并默认开启 allowlist** |
| 5 | 现网事实只读核对 | BASELINE.md | 阶段 1 报告 |
| 6 | 支付和 OAuth 回调的变更与回滚 | §4.4 | Google 控制台改动**需所有者** |
| 7 | web/ 迁移后的网站检查 | §12 | — |
| 8 | 现有 sub2api 实例的处理 | §10 | 方案**待 gateway 和所有者** |
| 9 | 导出前冻结写入（BATCH_UPDATE 刷盘） | §4.1，`drain-proof.sh` | 演练 A、A2、B |
| 10 | 窗口内只有一个网关写余额 | §4.1，§10 方案 A 的顺序，`rollback.sh` 守卫 | 演练 A2、D、E |
| 11 | 发布日志 | `$STATE_DIR/release.log`（每一步 UTC 时间戳）+ §14 | 演练 `drill/evidence/run8-release.log` |

## §14 发布日志

| UTC | 事项 | 结果 | 证据 |
|---|---|---|---|
| 2026-12-21T12:12:45Z | PR #30 网站发布（`ca0cb5a`） | 成功；3 个关键文件线上 sha256 与制品一致 | 备份 `/home/ubuntu/backups/pre-pr30-site.BtYW0uz6` |
| 2026-12-21T12:23:09Z | 两库加密备份 r1 | 成功，`consistent=yes` | `/home/ubuntu/backups/pre-sub2api-r1.J1epCdVp/MANIFEST` |
| 2026-12-21T12:28:49Z | F: 隔离恢复演练 | 计数完全一致，演练容器已销毁 | REHEARSAL.md §1 |
| 2026-12-21T12:59:34Z | 切流 / 回滚演练第 5 轮 | 全部通过 | `reports/drill-run5-*.log`（F:） |
| 2026-12-21T13:20:05Z | 演练第 8 轮（修正 B 的时序和 reload 竞态之后） | 11/11 通过 | `drill/evidence/run8-*` |
| — | 阶段 4 生产切流 | **未执行**，等待通知 | — |
