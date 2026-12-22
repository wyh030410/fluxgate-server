# sub2api 切流手册（new-api → 新建的独立 sub2api 实例 T）

范围：fluxgate.tech 网站和网关，以及管理域名 sub2api.fluxgate.tech。不含桌面端打包。
- 本目录归 release：切流和回滚脚本、T 的 compose、nginx 候选配置、对账 SQL、演练。
- sub2api 本身的实现、导入工具和反向追平工具归 gateway（PR #35 及后续），本目录只钉它们的提交号和 sha256。

三方（安全清单 §10 的叫法，脚本里的变量前缀相同）：

| 简称 | 是什么 | 切流前 | 切流后 |
|---|---|---|---|
| **N-old** | 现网 new-api（`new-api` + `postgres` + `redis`，127.0.0.1:3000） | 用户、key、余额账本，**唯一的余额写入方** | 封存（`restart=no`，已停止，数据保留到回滚窗口结束） |
| **S-old** | 现网 sub2api（`sub2api` + `sub2api-postgres` + `sub2api-redis`，127.0.0.1:8080） | 上游账号池；new-api 的 channel 1 经它调用上游；管理域名 | 封存（同上） |
| **T** | 新建的独立 sub2api 实例（[`target/docker-compose.yml`](target/docker-compose.yml)，项目 `fluxgate-sub2api-t`，127.0.0.1:18090，自己的库、Redis、密钥） | 隔离：外部不可达，不接受业务写入，只有导入工具写 | fluxgate.tech 和管理域名的唯一承接方 |

| 文件 | 内容 |
|---|---|
| [BASELINE.md](BASELINE.md) | 现网基线：镜像 digest、nginx 和页面 hash、版本四元组 |
| [ROUTES.md](ROUTES.md) | 旧网址路由归属、联调缺口、最终迁移 SHA 复验矩阵 |
| [REHEARSAL.md](REHEARSAL.md) | 备份恢复演练和交接 / 回滚演练记录 |
| [RESTORE-S-OLD.md](RESTORE-S-OLD.md) | S-old 恢复清单（脱敏） |
| `target/` | T 的 compose 和 `.env.example`（只有键名） |
| `scripts/` | `cutover.sh`（分阶段、可续跑）、`drain-proof.sh`、`backup-db.sh`、`restore-drill.sh`、`reconcile.sh`、`rollback.sh`、`switch-site.sh`、`lib.sh` |
| `nginx/` | 候选 nginx：`fluxgate-sub2api.conf`（切流后）、`fluxgate-maintenance.conf`（冻结）、`pool.hardened.conf` / `pool.maintenance.conf`（管理域名）、`fluxgate-limits.conf`、snippets（含 `fluxgate-sub2api-rootapi.conf`）、`fluxgate-admin-allow.conf.example` |
| `sql/` | 只输出计数、合计和内容指纹（md5）的对账 SQL，以及回滚后半段的逐用户账（邮箱只以 md5 出现），不输出行和个人信息 |
| `drill/` | 本地隔离演练（compose、种子数据、导入替身 `fake-import.sh`、反向追平替身 `fake-reverse.sh`、`run-drill.sh`、脱敏证据） |
| `PINS.env.example` | 发布时钉死的提交号、镜像、导入工具 hash、阻塞闸门 |
| `baseline/live-files.sha256` | 现网 nginx 和静态文件 hash，preflight 时复核 |
| `artifacts.sha256` | 本目录候选文件的 hash，preflight 时复核；`tools/deploy-check/check.sh` 也会检查 |
| `backup-pubkey.asc` | 备份加密**公钥**（私钥不在服务器上，也不和备份放在同一台机器或同一目录） |

## §0 能否开工（go / no-go）与所有者停止点

**阶段 4（生产切流）只在协调者明确通知后执行。** 通知的前提：
- sub2api 完整候选（T 的镜像 digest）已通过 coco、QA 和安全验收
- 数据对账已通过（两个来源分别核对，§5.3）
- §6 的阻塞闸门全部关闭

以下任一项不满足就不开工：
1. `PINS.env` 每一项都已填写，并且对应已审阅的提交号和 sha256（§1）。
2. 基线复核无漂移（§3）。
3. §6 的 `GATE_*` 全部为 `closed`，每一项注明证据。
4. 窗口前 24 小时内做过一次备份和恢复演练，计数一致（§8）。
5. T 已按 §7 第 0 步就位：所有者本人完成 T 的管理员合规确认，上游账号已在 T 上重新授权，T 隔离检查通过。
6. 回滚窗口内值守的人和时长已确定（所有者）。
7. 管理域名的运维 IP 白名单（`pool.hardened.conf` 里注释掉的 `include snippets/fluxgate-admin-allow.conf;`）已按所有者的决定处理：要么填好地址并取消注释、`nginx -t` 通过，要么所有者书面确认不启用（§9-4，安全 L8）。在此之前管理域名只靠登录限流和路径白名单（§4.8）。

所有者停止点（遇到就停下，报给协调者，不自行决定）：
- 对账不一致（任一来源）
- 封存差异超出 `quota_data`
- 隔离检查（G4）失败
- 回滚脚本以退出码 3 拒绝
- 任何 5xx 在开放后持续超过 5 分钟
- 发现真实扣费或支付回调落在冻结期内

## §1 钉死的制品

| 制品 | 钉法 | 当前值 |
|---|---|---|
| 网站静态文件 | 提交号 + `SHA256SUMS` | `ca0cb5a`（PR #30），已于 2026-12-21T12:12:45Z 上线，线上 hash 与制品一致 |
| 本目录 | `PIN_CUTOVER_COMMIT` + `artifacts.sha256` | 本 PR 合入后的提交 |
| T 的镜像 | `T_SUB2API_IMAGE`（digest）+ `PIN_T_IMAGE_ID` | 待 gateway 交付和验收（BASELINE.md §5 的第 4 项） |
| 导入工具 | `PIN_IMPORTER_PATH` + `PIN_IMPORTER_SHA256` | 待 gateway 交付 |
| 反向追平工具 | `PIN_REVERSE_TOOL_PATH` + `PIN_REVERSE_TOOL_SHA256`（`GATE_REVERSE_TOOL`） | 待 gateway 交付；演练用 `drill/fake-reverse.sh` 替身（§5.2） |
| 现网镜像 | `PIN_NEWAPI_IMAGE_ID` / `PIN_SOLD_IMAGE_ID` | 见 BASELINE.md §1 |

不引入任何视觉改版分支。发布前确认 main 上没有，如果有，停下并报告。

## §2 身份与权限

- 所有脚本都以 `ubuntu`（非 root）在主机上运行，需要提权的命令统一走 `sudo -n`（`lib.sh` 的 `SUDO`）。共用发布锁 `/home/ubuntu/staging/fluxgate-new-api-release.lock`，同一时刻只有一个发布在跑。
- 导入工具在主机上以一次性容器运行：读 N-old 和 S-old（都已封存）用**只读**连接，只写 T。不在主机上编译，只传 gateway 构建好、钉了 hash 的产物。
  - 只读的落实（安全 L11）：`cutover.sh import` 给导入工具传 `SOURCE_PGOPTIONS='-c default_transaction_read_only=on'`，工具对两个来源的每个连接都必须带上（`docker exec -e PGOPTIONS=…`，演练替身照此实现）。这是契约，不能阻止工具自己 `SET` 回去，所以导入后再**证明**：N-old 和 S-old 的计数、合计和内容指纹与封存水位逐行相同（`newapi-post-import.diff`、`sold-post-import.diff` 为空），否则 import 失败。
  - 如果 gateway 的正式工具改用独立的只读数据库角色，需要在两个来源库上建角色，这是对封存库的写操作，须所有者批准后在窗口前做，并在发布日志记录（§9-18）。
  - 只授予 SELECT 的角色（安全 N5）：`drill/import-ro-role.sql` 建 `cutover_import_ro`。它只有 public 下的 SELECT 权限，默认只读，并撤销了 `users_pw_backup`。`cutover.sh import` 把 `SOURCE_NEWAPI_DB_USER` 和 `SOURCE_SOLD_DB_USER` 传给工具。演练 RO 在两个来源库上证明：用这个角色执行 `SET default_transaction_read_only=off` 后再 UPDATE，或者执行 `BEGIN READ WRITE`，都报「permission denied」。对照组是库所有者只带会话默认值，同样的语句可以写。演练里这次交接的导入就是用这个角色读的。**正式工具里不得出现 `SET … read_only` 或 `BEGIN READ WRITE`**；生产角色须所有者批准。安全复核的结论是 L11「部分关闭」：只读角色在演练中已证明有效，生产库上还没有建。
  - 登录资格视图（版本 `fluxgate-authstate/1`，gateway 已确认列名和类型）：`sql/source-auth-state-nold.sql` 在 N-old 上建 `cutover_source_auth_state`，以及版本视图 `cutover_source_auth_interface`。每个 `users.id` 一行，只给出状态，不含密码 hash、TOTP 密钥、备用码、passkey 和第三方账号标识。不能确定的值是 NULL；导入遇到 NULL、缺行、重复行、缺列、版本不符或 `source_instance` 不符都必须拦下（`REVERSE-SOURCE-CONTRACT.md` §6）。安全复核 V1–V4 之后：停用或软删的账号，`oauth_only` 和 `oauth_login_available` 都是 false，账号状态未知时是 NULL；`two_fas.is_enabled` 为 NULL 时 TOTP 两列为 NULL；密码为 NULL 时 `oauth_only` 为 NULL。视图按所有者权限执行。`drill/source-auth-state-test.sh` 在 CI 和本地逐值比对 `drill/source-auth-state-expected.txt`。演练里的导入角色 `cutover_import_ro` 读不到任何凭据：`two_fas`、`two_fa_backup_codes`、`passkey_credentials`、`users_pw_backup` 整表撤销；其余表里存放密码、token、密钥或凭据的列（例如 `users.password`、`users.access_token`、S-old 的 `users.password_hash`、`accounts.credentials`）不在列级授权里。登录资格只通过视图读取（演练 AV）。生产上的授权由所有者决定。
  - S-old 的账号（coco 确认）：本轮只有 N-old 的客户走导入的用户映射，S-old 没有登录资格视图。基线是 S-old 有 1 个管理员、0 个普通用户（`SOLD_BASELINE_ADMINS`，默认 1）。`cutover.sh drain` 在封存 S-old、状态进入 old_frozen 之后，用只读事务按角色数一遍 S-old 的 users（`sold-users.txt`）。只要有任何其他账号（普通用户，软删的也算），或管理员人数不符，就以 1 退出，报出人数和 id（不报姓名和邮箱），状态停在 old_frozen，不做备份和导入：先由所有者决定这些账号怎么映射，然后用 `rollback.sh`（old_frozen → old_writable）退回，或者更新基线后重跑。演练 SU 验证这一点。其余约定：S-old 的管理员作为单独的来源对账（演练 R「管理员 1 = S-old」）；渠道和历史用量分开迁移；历史用量只作记录，不计费；占位余额不入账；N-old 管理员在 T 上的权限仍待所有者决定。
- T 的 `.env`（`/home/ubuntu/sub2api-t/.env`，0600）只含 T 自己生成的密钥：数据库和 Redis 密码、`JWT_SECRET`（T 自己生成，**不复用** S-old 的 `security_secrets`）、TOTP 加密密钥、管理员初始密码。preflight 只记录长度。
- 生产主机只有 2 核、3.8 GB 内存、没有交换分区。dump 用 `nice -n19` 和 `ionice -c3`，不在高峰做。T 的资源估算见 §10.4。

## §3 基线复核

`cutover.sh preflight` 自动复核以下内容，出现漂移就**暂停发布**：
- N-old、S-old 的 image ID 等于 `PINS.env`；T 的 image ID 等于已验收的候选
- `baseline/live-files.sha256` 全部匹配（nginx 站点、snippet、nginx.conf、`/var/www/fluxgate` 全部文件）
- `artifacts.sha256` 全部匹配

人工复核：
- **版本四元组**（BASELINE.md §5）：源码提交、上游标签、VERSION 文件、候选 digest。现网 S-old 是 0.2.26；仓库 `src/sub2api` 的提交 `9494105` 就是上游标签 v0.2.26，只有其中的 `VERSION` 文件仍写 0.2.25（上游未更新该文件）。候选 digest 待 gateway 交付，gateway 说明候选与 0.2.26 的差异（迁移、配置项、默认值）。
- 切流前在主机上再做一次 `sha256sum -c baseline/live-files.sha256`。任何人改过的文件都要先说明来由，再重做基线。

## §4 写入权交接（G5）、隔离（G4）、回滚追平（G6）

每一条都有演练，记录见 REHEARSAL.md。

### §4.1 状态机（G5）

写入权只有一份持久化状态（`$STATE_DIR/handover.state`），只按下面的方向推进，原子改名，在发布锁内：

```
old_writable → old_frozen → new_writable            交接（cutover.sh）
new_writable → new_frozen → old_writable            回滚（rollback.sh）
old_frozen   → old_writable                         开放前放弃（rollback.sh）
```

- 交接记录 `$STATE_DIR/handover.record` 在第一次进入 `old_frozen` 时创建一次（`handover_id`、`started_at`、`operator`），到 `new_writable` 追加 `new_writable_at`，**从不重写**。回滚后追加 `rolled_back_at` 并改名为 `handover.record.<id>` 归档；再次交接是新的记录。
- `cutover.sh handover` 依次执行 preflight → freeze → drain → backup → import → verify → open，已完成的阶段跳过，所以**中途被杀可以直接重跑**。状态已是 `new_writable` 时，任何阶段都以退出码 2「已完成」拒绝。演练 H1：第一次在 backup 之后 `kill -9`，重跑完成，第三次退出码 2，只有一条记录。
- `handover` 结束时再断言状态是 `new_writable` 且 open 已完成，否则以退出码 1 失败，不打印「complete」（安全 L2）。回滚时先删阶段标记、再推进到 `old_writable`，所以被杀在两步之间也不会留下「状态 old_writable + 全部阶段标记」的组合。演练 L2：人为放回全部标记后，`handover` 退出码 1，状态不变。
- **不放行缺失的状态**（安全 L3）：状态文件不存在时，只有在 `$STATE_DIR` 里也没有任何交接痕迹（记录、归档、阶段标记、开放水位）时才视为 `old_writable`，首次 preflight 会显式写入；有痕迹而缺状态文件时 `hstate` 返回 `missing`，cutover 和 rollback 都拒绝。rollback 还要求状态文件存在（`STATE_DIR` 指错时不会说「没有可回滚的」）。演练 L3。
- 回滚完成后，这次交接的所有文件（水位、封存快照、diff、追平结果）移到 `$STATE_DIR/archive.<handover_id>/`，下一次交接从全新的水位开始（避免 drain 沿用上一次的 `sold-sealed.txt`）。

### §4.2 交接各阶段

- **切流前**：N-old 是唯一的余额写入方。S-old 只经 N-old 的 channel 1 记用量（不是独立账本）。T 隔离（§4.4），不接受业务写入：支付渠道 0、有效优惠码 0（preflight 检查）。只有导入工具写 T。
- **冻结**（`freeze`）：fluxgate.tech 和管理域名都切到维护配置。
  - 模型 API、登录页、控制台和其余入口返回 503，带 `Retry-After: 600` 和 `X-Fluxgate-Mode: maintenance`。
  - `/api/v1/*`（new-api 的桌面接口和 `settings/public`）同样返回可重试的 503：404 可能被桌面端当成永久错误而让用户掉线（安全 I1c，演练 M）。
  - 其余 `/api/*` 返回 **404** JSON：维护配置引入 `fluxgate-retired.conf`，它的 `/api/` 兜底对退役的 new-api 网页接口生效，与切流后一致。冻结期间任何 API 都不可写。静态页面和下载照常。
  - 支付回调返回**可重试**的 503，**不返回 404**（retired.conf 里单独列出，现网支付配置为 0，§4.5）。管理域名整站 503。
- **排空、刷盘证明与封存**（`drain`）：
  - N-old（`drain-proof.sh`）：
    1. 确认维护模式已生效。
    2. HTTP 排空：容器内到 3000 端口的 ESTABLISHED 连接为 0。
    3. 批量刷盘证明，满足其一：排空之后出现一对 `batch update started` / `batch update finished`；或排空之后静默 2×间隔+2 秒，且没有未完成的 started。
    4. 取两次水位，必须完全相同。
    5. 封存：`docker update --restart=no` 后 `docker stop -t 30`。停止后的水位 `newapi-sealed.txt` 与停止前的差异**只允许 `quota_data`**。
    - **改配置、固定 sleep、kill 都不算刷盘**。演练实验 B 证明：停容器会丢掉最后一个周期的扣费。
    - 已封存时重跑：核对封存水位仍然成立，然后直接继续。
  - S-old：
    1. Redis 里**没有在途状态**：`billing:inflight*`（在途预扣，只在 Redis 里）和 `concurrency:account|user`（并发槽）都为 0（`lib.sh` 的 `redis_inflight_keys`，只计数）。`billing:balance` 是数据库的读缓存，不计入。只读核对确认：现网没有只存在于 Redis 的余额或计费状态。
    2. 封存 S-old，写 `sold-sealed.txt`。**从此只有 T 持有并刷新上游凭据**（§4.6）。
  - 状态 `old_writable → old_frozen`，交接记录创建。
- **源快照**（`backup`）：两库加密备份（§8），并写 `source-snapshot.txt`：两份 dump 的 hash、两份封存水位的 sha256 和关键合计。导入只以这两份封存状态为准。
- **导入**（`import`）：再做一次隔离检查，写 `t-pre-import.txt`，然后运行钉死 hash 的导入工具。工具契约（gateway）：
  - 只读两份已封存的源库，只写 T；按源 ID 幂等，重跑不会重复导入。
  - 每条记录带来源：N-old 的用户和 key 标 `new-api:<id>`，S-old 的历史用量 `request_id` 前缀 `s2a-old:`（G1）。
  - N-old 用户全部映射为普通用户（G3），余额 = `(quota + aff_quota) / 500000` 美元。N-old 的管理员不带管理员权限；需要的话由所有者批准（`APPROVED_NOLD_ADMINS`）。
  - S-old 的 485 条历史用量**只作记录**：不改余额，不写 `usage_billing_dedup` / `billing_usage_entries`（G2）。
  - 不读 `users_pw_backup`。
- **核对**（`verify`）：隔离检查，然后 `reconcile.sh` 分来源核对（§5.3）。gateway 的逐用户对账同时进行。
- **开放**（`open`）：
  1. 最后一次隔离检查。
  2. T 的在途 Redis 键为 0。
  3. 写开放水位 `t-open-watermark.txt`（计数、合计和内容指纹，§5.1）。
  4. 状态 `old_frozen → new_writable`（先改状态，后切流量；两步之间被杀，重跑 open 只补切站点）。
  5. fluxgate.tech 切到 `fluxgate.sub2api`，管理域名切到 `pool.hardened`（都反代 T），连续 5 次探测都是新模式才算生效。
  6. 复查 T 的端口仍只在回环上。
- preflight 还断言 T 容器的 `RUN_MODE=standard`（计费开启）和 `SECURITY_CSP_ENABLED=true`（安全 L4、L6）；compose 里两者固定，deploy-check 静态断言。
- 有剩余额度、仍然有效的**有限额 key** 如果不能等价迁移，就推迟切流（`GATE_LIMITED_KEYS`）。现网 36 个 key 全部是 `unlimited_quota=true`，有限额 key 为 0，但开窗时要复查。

### §4.3 基线复核（漂移即暂停）

见 §3。镜像 digest、nginx 配置、页面 hash 在 preflight 复核一次，开放前由 open 阶段的隔离检查再确认 T 的端口。

### §4.4 T 在开放前不可达（G4）

T 只在 `127.0.0.1:18090` 发布一个端口；数据库和 Redis 不发布端口；T 在自己的网络 `fluxgate-sub2api-t-net` 上，不接入 `new-api_default`。这些由 compose 固定，`tools/deploy-check/check.sh` 静态断言。`lib.sh` 的 `t_isolated` 在 preflight、import、verify、open 各跑一次：
- `docker port` 只有 `-> 127.0.0.1:18090`；T 的数据库和 Redis 没有端口
- T 不在 `new-api_default` 上
- `ss -ltn` 里 18090 只监听回环
- 开放前：`nginx -T` 里没有任何启用的站点指向 18090
- 开放前：T 自己的访问日志里没有回环和 docker 网段以外的客户端

外部探测（演练 G4，生产窗口前照做一次）：从 bridge 网络的容器连宿主机网关的 18090、从 N-old 的网络解析 T 的容器名、从宿主机非回环地址连 18090，都必须不通。DNS：fluxgate.tech 和 sub2api.fluxgate.tech 都解析到生产主机的同一个公网地址，没有任何指向 T 的记录（阶段 1 只读核对）。

### §4.5 支付和 OAuth 回调

| 回调 | 现网 | 冻结期间 | 切流后 | 回滚 |
|---|---|---|---|---|
| 6 个 new-api 支付回调（ROUTES #24） | new-api；支付配置 0，订单 0，14 天 0 次命中 | 503 可重试 | 503 可重试（`fluxgate-retired.conf`）；T 支付渠道保持 0，直到所有者启用 | 切回 new-api 配置即恢复 |
| Google OIDC `/oauth/oidc` | new-api，`https://fluxgate.tech/oauth/oidc`，14 天 15 次成功回调 | 503 | `/oauth/*` 302 到 `/login`；T 的回调为 `/api/v1/auth/oauth/oidc/callback`（契约待验，`GATE_OAUTH_CALLBACK`） | 旧回调地址一直保留在控制台，切回即恢复 |
| 桌面 `/oauth/desktop/authorize` | new-api | 503 | 503 `pending_contract`，直到 `GATE_DESKTOP` 关闭 | 切回即恢复 |

Google 回调**新增 → 并存 → 恢复**（控制台由所有者维护，release 不登录、不操作；先在隔离环境用测试 OAuth 客户端演练）：
1. 新增：窗口前，所有者在 Google 控制台给同一 OAuth 客户端**加上** T 的回调 `https://fluxgate.tech/api/v1/auth/oauth/oidc/callback`，**不删**旧的 `https://fluxgate.tech/oauth/oidc`。
2. 并存：两个地址同时登记。切流前旧地址生效，切流后新地址生效，回滚无需改控制台。所有者用测试账号在两侧各登录一次。
3. 恢复：回滚窗口结束、所有者确认后，再从控制台删除旧地址；如果回滚，保持两个地址不动。
4. 每一步在发布日志记 UTC 时间和操作人，不记客户端密钥。

### §4.6 上游凭据（G5 / G7）

- T 在**自己的**管理端重新授权上游账号（OAuth 重新登录），**不复制** S-old 的令牌。只有一个实例持有并刷新上游令牌，避免两边刷新互相作废。
- 如果确实无法重新授权、必须复制：先在 S-old 停用该上游账号，确认 S-old 不再刷新后，再让 T 开始刷新。
- S-old 的上游 key 按 key 规则处理：不导入 T；S-old 封存后不再使用；是否轮换由所有者决定（G7）。
- drain 阶段封存 S-old 本身就保证了切流后 S-old 不会刷新令牌；回滚时先停 T，再启动 S-old（`rollback.sh` 的顺序）。

### §4.7 回滚追平（G6）

- **T 第一次业务写入之前**：可以直接回滚（§5.1）。
- **之后**：不得从备份覆盖。只能把 T 上的增量按**稳定事件 ID 去重**回放到 N-old。反向追平工具由 gateway 提供。
- **反向追平工具未就绪是切流的阻塞项**（`GATE_REVERSE_TOOL`）。`rollback.sh` 的接入已完成（§5.2），工具契约见 `REVERSE-SOURCE-CONTRACT.md`。
- gateway 2026-12-21 交付了 `7fd8690`（`cutover-replay`，CI 全绿）。它只有 `reconcile` 子命令，也就是独立核对器：用两个只读 DSN 读两边的 N3 视图，只在目标额度大于来源时报 `permission_expanded`。它没有 `capabilities`，也没有写 N-old 的 `catch-up`。
- 所以把它钉作追平工具时，覆盖闸门会拒绝（演练 E2r，退出码 3）。它已经作为 §5.2 第 5 步的独立核对器接入，并在演练 E2a、E2b、E2 上跑过。追平本身仍由演练替身完成，正式的追平工具还要等 gateway 交付。

### §4.8 切流后对外开放的路径（安全 M1、L5、L6、L7）

sub2api 0.2.26 除了 `/v1`、`/v1beta` 以外，还在根路径注册了一批模型接口（`routes/gateway.go` 的 rootRoute 别名、`/v3` 和 `/api/v3` 前缀、`/backend-api/codex`、`/antigravity`，`routes/mcp.go` 的 `/.well-known/oauth-*`）。2026-12-21 只读核对生产最近 14 天（nginx 访问日志和 S-old 的 http.access 日志，只看汇总）：这些路径**没有一次成功的外部调用**。S-old 14 天 485 条用量全部来自 `/v1/messages`；nginx 的 43 次 2xx 全是扫描器探测（`/v3/.env`、`/live/.env`、`.../cache.php` 等）拿到的 SPA 兜底页。所以直接关闭，不需要所有者决定：
- **按实际生效的配置核对**（安全 R1）：`check.sh` 用官方 nginx 镜像对两个站点（原样一次、打开运维白名单一次）跑 `nginx -T`，再用 `tools/deploy-check/nginx-scope.awk` 从导出的配置里把 include 展开，逐个 server、逐个 location 列出所有 `*_pass`、`rewrite`、`error_page` 和命名 location，要求与审定清单 `tools/deploy-check/cutover-proxy-scope.txt`（21 行，目标都是 `http://127.0.0.1:18090`）完全一致。静态检查同时保留：去掉注释后，站点文件和它引用的片段里不得有 `proxy_pass`、`18090`、`error_page`、`location @`，只能 include 审定过的片段，SPA 的 `rewrite` 必须是生效的（不能被注释掉）。变异测试（在 `check.sh` 里）要求以下四种改动都能被拦住：直接写 `proxy_pass`、`error_page 404 = @t` 加命名 location、注释掉 rewrite、include 未审定的文件。
- **fluxgate.tech**（`fluxgate-sub2api.conf`）也改成**白名单**（安全 N1）。放行的只有：
  - `/v1/`、`/v1beta/`，都套 `fg_api` 限流；
  - `/api/v1/`；
  - `/setup/status`、`/health`、`/assets/`；
  - 根目录的静态文件；
  - SPA 的 27 个客户端路由前缀，转发时改写成 `/`，与管理域名同一份清单。
  
  其余一律返回 404 JSON，包括今后新版本加在根路径上的任何路由。snippet `fluxgate-sub2api-rootapi.conf` 仍然保留，作为第二道防线。
- **管理域名**（`pool.hardened.conf`）改成**白名单**：只把 `/api/v1/`（auth 套 `fg_auth`、admin 套 `fg_admin`、其余套 `fg_api`）、`/setup/status`、`/health`、`/assets/`、根目录静态文件和 SPA 的客户端路由转给 T；SPA 路由转发时路径改写成 `/`（不带参数），T 的任何网关处理器都匹配不到。其余一律 404，包括 `/v1`、`/v1beta`、全部根路径模型接口和扫描路径。
- `tools/deploy-check/check.sh` 从 `src/sub2api` 源码读出根路径路由和前端路由。下列任一情况都会失败：
  - 根路径路由没被 rootapi 关闭；
  - SPA 路由不在白名单里；
  - 两个站点的 SPA 清单不一致；
  - 二者冲突；
  - 两个站点上有不在审定清单里的 location 会转发给 T（结构断言）；
  - `internal/server` 下所有非测试 `.go` 文件里的路由字面量，出现了审定清单 `tools/deploy-check/sub2api-route-segments.txt`（251 个首段）以外的首段（`route-inventory.sh`）。不论用的是哪个接收者变量、写在哪个文件里、是 `Handle` 还是前缀循环都算。
  
  `route-mutation-test.sh` 每次都会做四种变异：`r.Handle`、新文件、改名的接收者、前缀循环里加 `/v4`。四种都必须被拦住。负例（多一个转发的 location、SPA 清单漂移、去掉 404 兜底、管理域名转发 `/v1/`）都失败（`reports/r2-deploy-check-neg3.log`）。换 sub2api 版本时，先审新的首段再更新清单（ROUTES §5）。`cutover-urls.tsv` 两个域名各有这些路径的行（演练 C）。
- **CSP**（L6）：由 sub2api 自己下发 nonce CSP，nginx 不再加第二个 CSP；`cutover-urls.tsv` 在两个域名上断言 `Content-Security-Policy` 头带 nonce。HSTS 由所有者决定（§9-16）。
- **error_log 与查询串**（L7）：nginx 没有办法去掉 error_log 请求行里的参数。`limit_req_log_level warn` 让限流拒绝在默认的 error 级别下不写 error_log（最常见的情况）；上游错误（连 T 失败或超时）、请求体过大（413）和 `open() failed`（静态文件不存在）仍会以 error 级别写入带查询串的请求行，**这是接受的残余风险**（安全复核：L7 部分接受）：error.log 是 0640 `www-data:adm`，随 access.log 轮转。演练 F 同时检查 access.log 和 error.log 里没有 CANARY。
- **日志轮转**（L5）：T 的三个容器都用 json-file，`max-size 20m`、`max-file 5`（每个容器最多约 100 MB），deploy-check 断言。

## §5 回滚

`scripts/rollback.sh` 在发布锁内运行。它接受 `new_writable`、`new_frozen`、`old_frozen` 三种状态；`old_writable` 下什么也不做。

### §5.1 直接回滚（T 没有业务写入）

1. 两个站点切到维护配置，等生效。状态 `new_writable → new_frozen`。
2. 守卫：用开放水位 `t-open-watermark.txt` 和此刻的水位比对 T 的业务表：用户、key、用量、计费、支付、订阅、兑换、身份、幂等等，以及全部合计。水位里还有**内容指纹**（安全 L1，`sql/sub2api-counts.sql`）：对 users（状态、邮箱、密码哈希、余额、角色、并发等）、api_keys（状态、额度、已用、到期、分组、IP 名单）、groups、accounts（配置和凭据的哈希，不含运行时调度字段）、user_subscriptions、user_allowed_groups 各算一个 md5。所以计数和合计不变的改动（例如在 T 上封禁一个用户、改 key 到期、两笔方向相反的余额调整）也会被看到。只在登录或读取时变化的列（`last_login_at`、`last_used_at`、`updated_at`）不计入，登录不会挡住回滚。基线缺失或为空时直接拒绝（L3）。**有差异就进入 §5.2。**
3. 封存 T 之前先排空（安全 N6）：T 的 Redis 里在途预扣和并发槽键（`billing:inflight*`、`concurrency:account|user`）都要归零，最多等 `T_DRAIN_WAIT` 轮；`usage_logs` 和 `usage_billing_dedup` 还要连续两次读数不变。之后才封存 T。等不到就 `die`，T 不封存，状态保持 `new_frozen`（演练 N6）。
   - Redis 读不到（安全 R3）时，状态按**未知**处理，不当作 0。容器停了、密码错（NOAUTH / WRONGPASS）、PING 不是 PONG、扫描报错，都算读不到。这时 `redis_inflight_keys` 返回 `unknown`：回滚以 5（READ ERROR）停下，T 不封存，状态保持 `new_frozen`（演练 R3：密码错、Redis 停掉两种情况）。`cutover.sh drain` 读不到 S-old 的 Redis 时，在封存之前停下，状态仍是 `old_writable`（演练 R3d）；`cutover.sh open` 读不到 T 的 Redis 时不开放，状态仍是 `old_frozen`（演练 R3o）。
4. 启动 S-old（`unless-stopped`），等健康，核对它与 `sold-sealed.txt` 一致（计数、合计，以及 users、api_keys、groups、accounts 的内容指纹）。
5. 启动 N-old（`always`），等健康，核对 users / tokens / logs / top_ups 的计数、合计和指纹与基线一致（`newapi-sealed.txt`，追平后是 `newapi-caughtup.txt`）。
6. 切回 `fluxgate.pre-cutover` 和 `pool.pre-cutover`，连续 5 次探测都不是维护模式才算生效。
7. 先清除阶段标记，再把状态推进到 `old_writable`（L2）；交接记录归档，这次交接的文件移到 `archive.<id>/`。
   - 如果在推进到 `old_writable` 之后、归档完成之前被杀（安全 N4）：重跑 `rollback.sh` 会发现状态是 `old_writable` 但交接记录还在，于是补做归档并返回 0。
   - 在此之前，`cutover.sh preflight` 只要看到还在的交接记录就拒绝，不会沿用上一轮的封存水位和交接 id（演练 N4：preflight 拒绝 → rollback 补归档 → 新一轮交接拿到新 id，回滚通过）。
   - 归档的顺序（安全 R2）：先把这次交接的文件全部移进 `archive.<id>/`，**最后**才改名交接记录。所以「交接记录还在」就表示归档还没完成：在任何一步被杀，preflight 都会拒绝，重跑 `rollback.sh` 会把归档做完。旧版本的顺序反过来（先改名记录，再移文件），中途被杀会把封存水位、`t-pre-import.txt`、`reverse.done` 等留在 `STATE_DIR`。对这种情况，preflight 只要看到归档之外还有上一轮的文件（`handover_leftovers`，本阶段自己的标记除外）就拒绝；重跑 `rollback.sh` 会把它们归档。演练 R2 用 `CUTOVER_DRILL_KILL_AT=archive-before-record`（只在演练里用）在两步之间真的 `kill -KILL`，也演练了旧顺序留下的文件。

演练 D（允许）、L1（只改用户状态也拒绝）、E（无工具时拒绝）均通过。

### §5.2 T 已有业务写入：回滚的后半段（安全 M3、N3）

守卫发现差异后，`rollback.sh` 走下面的流程。站点切到维护以后，每一种停下的情况都单独打标签，并且都让站点留在维护、状态留在 `new_frozen`：
- 前提不满足：`ROLLBACK REFUSED`，退出码 3。
- 发布侧自己的对账有差异：`ROLLBACK STOPPED (RECONCILE DIFFERENCE)`，退出码 4。
- 发布侧要读的库读不到或读出为空：`ROLLBACK STOPPED (READ ERROR)`，退出码 5。
- gateway 的核对器非零退出：`ROLLBACK STOPPED (VERIFIER FAILED)`，退出码 6。
- 其他错误：`FATAL`，退出码 1。

**是否继续，只由发布侧自己的检查决定。** 核对器的输出不参与判断（QA 2.4、2.5：`7fd8690` 漏报目标偏低、缺失和多余）。

**诊断输出（QA M1、N2，coco/gateway (a)，coco 第四轮口径）**：工具和核对器的原始输出**不写到任何地方**，不依赖退出时或下次启动时的清理。
- 先校验 DSN：`PIN_REVERSE_ENV_FILE` 里的 `CUTOVER_SOURCE_DSN`、`CUTOVER_TARGET_DSN` 必须是 `postgres://用户:密码@主机[:端口]/库[?参数]`（用户、密码、主机、库名只允许安全字符，密码里的特殊字符用百分号编码）。不符合就拒绝（退出码 3，分类 `dsn_invalid`），工具和核对器都不启动，日志只写变量名，不写值。
- 原始输出通过管道交给内存里的分类器（`classify_stream`），只有下面的白名单行和分类落盘；不建临时目录、不写临时文件（CI 断言 `rollback.sh` 里没有 `mktemp`）。旧版本留下的 `cutover-raw.*` 目录在开头删掉。
- 落盘的 `reverse.out`、`reverse-verifier.out` 只保留白名单里的结构化行：计数（`reverse_*=N`）、`account=<n:|t:id> field=<字段> reason=<原因>`、`reconcile_differences=N`，再加 `exit=` 和一个固定的分类 `category=`：`dsn_invalid`、`auth_failed`、`connect_failed`、`permission_denied`、`interface_mismatch`、`not_frozen`、`reconcile_difference`、`verifier_failed`、`tool_failed`、`refused`。日志里的停止原因也只写分类。
- 最后再查一遍：从 `PIN_REVERSE_ENV_FILE` 的 DSN 里取出密码（URL 用户信息、`user:密码@`、`password=`），`STATE_DIR` 下（含 `release.log`）任何一行含有它就删掉这一行。
- 演练 E2c 用 6 种畸形 DSN（URL 端口非法、无 scheme、URL 带两个 `@`、无 scheme 带 `/`、无 scheme 带空格、URL 带 `/`）证明：都在启动工具和核对器之前被拒（退出 3，`dsn_invalid`），`STATE_DIR`、`release.log`、证据和临时目录里都没有密码。演练 N1 在追平中途 `kill -9` 整个进程树后，同样查到 0 个含 DSN 密码的文件。

**追平会话（QA N1，coco 第四轮口径）**：writer 的写入范围和核对器看到的 `frozen` 只在发布侧的追平会话活着时存在。
- `rollback.sh` 在调用工具之前，用 N-old 的所有者（或超级用户）开一个会话，拿住 advisory lock `(8095, 1)`（`lib.sh` `catchup_hold_begin`），核对器跑完就关掉。`cutover_ro.catchup_active()` 只认这种会话；writer 自己拿这把锁不算。
- N-old 上 `cutover_ro.handover_state` 现在是视图：记录在 `handover_state_rec`，只有会话活着时才显示 `new_frozen`，否则显示 `new_frozen_inactive`。所以接口文件（`fluxgate-n3/1`，**没有改**）里的 `frozen` 和 `reverse_scope_ids()` 只在那段时间为真或非空。
- 会话由一个子 shell 喂给 psql，子 shell 每秒检查 `rollback.sh` 还在不在。进程被杀（包括 `kill -9`）时，psql 的输入关闭，会话和锁在一秒左右消失（演练 N1；锁测试 `reports/n1-locktest.log`）。
- 每次 `rollback.sh` 一开始先打印 `writer_check` 行，并删掉其他交接的范围行；N-old 重新开放之前，先关会话、清空范围、把写入状态写成 `released`，再检查一遍，检查不过就不开放 N-old。`cutover.sh preflight` 也会清空残留范围、把上一次留下的写入状态归档，并要求检查通过。
- 只看数据库就能确认：`cutover.sh writer-check`（只读，不拿发布锁）打印一行 `writer_check|recorded=…|effective=…|catchup_session=…|frozen=…|scope_rows=…|writer_can_write=…`；writer 能写或 `frozen` 为真时退出 1，读不到 N-old 时退出 5。

**反向追平工具没有钉住时（生产现状，`GATE_REVERSE_TOOL` 保持阻塞），第 0 步之前就以退出码 3 拒绝**，站点保持维护、状态停在 `new_frozen`，由所有者决定向前修复 T，或等工具交付。工具契约见 `REVERSE-SOURCE-CONTRACT.md`。

0. **覆盖闸门（N3）**：运行 `PIN_REVERSE_TOOL_PATH capabilities`。工具必须为 21 个 N3 字段各声明一行 `covers=<字段>`（契约 §3、§4）。缺任何一个就拒绝（退出码 3），日志里列出缺了哪些。这一步在动 N-old 之前。另外还要钉住独立核对器 `PIN_REVERSE_VERIFIER_PATH` / `_SHA256` 和 DSN 文件 `PIN_REVERSE_ENV_FILE`（0600），否则同样拒绝。
1. **冻结 T**：先按 §5.1 第 3 步排空并封存 T 的应用（N6）。数据库保持运行，只供读取。然后写 `t-final-watermark.txt`，并确认此后 T 不再变化。
2. **N-old 存不下的字段不许变**：这些是只有 T 才有的字段，包括并发、RPM、专属分组、订阅、平台额度，以及 key 的黑名单和 5h/1d/7d 限额。用 `sql/t-user-fixed.sql` 和开放时保存的 `t-open-fixed.txt` 比对。在 T 上注册的用户必须是默认值。有变化就拒绝（退出码 3），并把每个客户的每个字段写进 `t-fixed.diff`（演练 N3T 逐项证明）。
2a. **映射和写入范围（QA H1、H2，coco/gateway (b)）**：
   - 先检查 N-old 上装了反向接口（`cutover_ro.reverse_scope` 和行级安全），没有就拒绝（退出码 3）。
   - 把 N-old 的写入状态（`cutover_ro.handover_state`）写成 `new_frozen` 和**本次**交接 id。
   - 按 T 的导入回执算映射，只用稳定 id，不看用户名，也不看 notes（`lib.sh` 的 `reverse_scope_write`）。以下任何一种情况都拒绝整批（退出码 3），本次交接的范围保持为空，N-old 没有被写：一个 T 用户有多条用户回执；一个 T key 有多条 key 回执；两个 T 用户映射到同一个 N-old 用户；回执指向不存在的 N-old 用户；开放前就存在的 T 用户没有回执；一个 T 用户既有回执、又在本次交接的登记表里；key 回执指向不存在的或别的用户的 token；同一来源下出现 `user`、`key` 以外的回执类型；两个 T key 指向同一个 N-old token（`token_mapped_twice`，安全 H2b：现在的回执主键已排除，253 改主键时仍然有效，演练 MAP 临时去掉主键验证）；开放前就存在的 T key 没有 key 回执。日志只报 id 和原因（`reverse-scope.txt`）。
   - 回执指向 N-old 管理员或 root（role ≥ 10：管理员 10，root 100）的 T 用户不进入范围，只计数（`admin_excluded`）。writer 碰不到它们；它们在 T 上如果有变化，发布侧的逐用户对账会停下（退出码 4）。
   - 映射写进 `cutover_ro.reverse_scope`（交接 id、T 用户 id、N-old 用户 id；N-old id 为空表示在 T 上注册）。
3. **N-old 未被动过**：N-old 的应用仍是封存状态。先核对它与 `newapi-sealed.txt` 一致，再写两份「追平前」的账：逐用户的 `reverse-n-before.txt`（`sql/newapi-user-ledger.sql`），以及 N-old 独有字段的 `reverse-n-fixed-before.txt`（`sql/newapi-user-fixed.sql`，包括用户分组、订阅和 key 的模型限制）。
4. **反向追平**：`PIN_REVERSE_TOOL_PATH catch-up --state $STATE_DIR`，环境变量见契约 §4。
   - 只读 T，只写 N-old 的库，不碰 S-old；在一个事务里完成；幂等。
   - 按客户回放：余额、状态、邮箱、在 T 上改过的密码、删除、在 T 上注册的用户；T 自己的扣费写成消费日志（type 2，`request_id = reverse:<T 的 request_id>`）并计入 `used_quota`。
   - 每个格式的 key 都要回放（包括非 `sk-` 的自定义 key）：启用和吊销、到期、额度（无限或剩余单位）、分组名、IP 白名单。
   - 收紧（吊销、缩短到期、减额度、加 IP 白名单）必须带回；带不回的必须拒绝（退出码 3）。
5. **对账**，任何一项不通过就退出 1，状态保持 `new_frozen`：
   - 逐用户（`reverse-reconcile.diff` 必须为空）：两边各出一行一客户，键是 `user_ref`，不落个人信息。比对余额、状态、全部启用 key 的指纹、密码，以及扣费增量。key 指纹覆盖每种格式：值的 md5、到期、额度、分组、IP 白名单。
   - N-old 独有字段在追平前后不变（`n-fixed.diff` 为空）。
   - 可选的独立核对器：gateway 的 `cutover-replay reconcile fluxgate-sub2api-t`。`7fd8690` 不作为切流工具验收，只当核对器用。它在一次性容器里运行，挂上 T 和 N-old 两个网络。两边的 DSN 都用角色 `cutover_reverse_ro`，这个角色只能读接口文件 `sql/cutover-n3-interface.sql`（版本 `fluxgate-n3/1`，两边共用、各自钉住）里的四个视图。退出 0 并输出 `reconcile_differences=0` 才算通过；非零就停下（退出码 6）。
6. **新基线**：写 `newapi-caughtup.txt` 和标记 `reverse.done`。此后守卫以 `t-final-watermark.txt` 为基线，N-old 以 `newapi-caughtup.txt` 为基线。中途被杀后重跑 `rollback.sh` 会从这里继续，不会重复追平。然后接着做 §5.1 的第 4–7 步。

最小权限（gateway、QA 复核）：
- `cutover_reverse_ro`（核对器）：只读接口文件里的四个视图。
- `cutover_catchup_ro`（追平工具读 T）：只读 `cutover_ro.t_*` 视图。
- `cutover_reverse_writer`（追平工具写 N-old）：列级授权，加上行级安全（QA H1）。
  - 可以改：`users` 的余额、已用、状态、邮箱、密码、删除；`tokens` 的状态、到期、额度、分组、IP 白名单。
  - 可以插：新 key、消费日志。**不能插 `users`**：在 T 上注册的客户只能通过 `cutover_ro.register_t_user()` 建。
  - 行：`users`、`tokens`、`logs` 都开了行级安全（不强制，表所有者和超级用户不受限）。writer 只看得到、改得到 `cutover_ro.reverse_scope_ids()` 里的用户：N-old 写入状态是 `new_frozen` 时，本次交接 id 在 `reverse_scope` 里映射到的用户，加上 `register_t_user` 为本次交接、且仍在范围里的 T 用户建的用户（映射被拒绝时范围为空，writer 一行也看不到）；永远不含 role ≥ 10 的用户（管理员 10、root 100）。QA 建议的「不含 id 1」没有照搬：new-api 的 root 是 role 100，id 1 不一定是 root（演练库里 id 1 就是普通客户 drill1），按角色排除已经覆盖 root。别的状态下这个集合是空的，所以交接结束或归档后 writer 什么也碰不到。
  - 碰不到：`role`、`group`、`aff_quota`、访问令牌、模型限制；也不能 DELETE、TRUNCATE、setval，或访问其他表。
- `cutover_reverse_definer`（NOLOGIN）：两个 SECURITY DEFINER 函数的所有者，`search_path` 固定。
  - `reverse_scope_ids()`：上面说的用户集合。
  - `register_t_user(交接 id, T 用户 id, …)`：只对当前冻结的交接、只对范围里没有 N-old id 的 T 用户建一个普通用户（role 和 group 取默认值，插入策略拒绝 role ≥ 10），每个（交接，T 用户）只建一次，重跑返回同一个 id。用户名是 `t2a-<T id>`；这个名字已被占用时用 `t2a-<T id>-<6 位十六进制>`。映射看登记表 `cutover_ro.reverse_registered`，不看用户名。
  - 它只能读 `users(id, username, role)`、插普通用户、写登记表。
- 其他角色的行：每张表有一条 `fluxgate_cutover_others` 策略，不是 writer 或 definer **成员**的角色照旧看到全部行（安全 H1b：按成员关系排除，不按名字。继承了 writer 的角色只能拿到 writer 的范围，碰不到 root 和管理员）。writer 和 definer 被规范成 NOSUPERUSER、NOBYPASSRLS、NOINHERIT、不能建库建角色；两者都不能有成员，也不能属于别的角色，否则 apply 直接停下；权限检查也断言这些和三张表开了行级安全（演练 WR、PRIV）。
- 但行级安全会影响**备份**（安全 M3b）：表所有者、超级用户和有 BYPASSRLS 的角色不受影响；其他角色直接 `pg_dump` 这三张表会报错，要加 `--enable-row-security`（通过放行策略能导出全部行）。release 自己的备份（`scripts/backup-db.sh`）用容器里的 `root`（超级用户、表所有者），不受影响；有没有别的备份或监控角色要所有者核对（§9-18）。
- PUBLIC（QA M3）：数据库的 CONNECT、schema public 的 USAGE、函数的 EXECUTE 都**不动**。只从 PUBLIC 收回数据库的 TEMPORARY 和 CREATE，以及 schema public 的 CREATE。
  - 收回之前，先把现有的每个登录角色（cutover 角色除外）原来从 PUBLIC 拿到的这几项显式授给它；收回之后逐个比对 CONNECT、TEMPORARY、CREATE、schema USAGE、schema CREATE，只要有一个登录角色少了一项，就报错。
  - 比对的范围（QA N5）：所有非超级用户角色，登录角色和 NOLOGIN 组角色都算（组角色就是 `SET ROLE` 能到的地方），只排除 `pg_*` 和发布侧按名字管理的 5 个 cutover 角色；别的 `cutover_*` 角色（比如 gateway 的）也比对。比的是生效权限，包括继承来的。
  - 报错只撤销 PUBLIC 这一块（安全 M3b）：SQL 文件不是一个事务，之前已经执行的建表、建角色、授权、函数和行级安全会留下；修好原因后整个文件可以重跑。
  - apply 输出里有 `public_acl_before`、`public_acl_after`、`other_login_roles` 和 `other_group_roles`，这就是收紧前后的快照。执行时先写到临时文件再改名（原子写入，演练也这样做），生产上由所有者先核对（§9-18）。
  - cutover 角色显式拿 CONNECT。writer 另外显式拿 TEMPORARY，因为演练替身在一个事务里用临时表暂存 T 的行；gateway 的工具如果用不到，就不要给。
- N-old 的写入状态（记录在 `cutover_ro.handover_state_rec`，视图 `cutover_ro.handover_state`；QA M4、N1，coco/gateway (b)）：每次状态变化都写上**当前**交接 id。`drain` 写 `old_frozen`，`open` 写 `new_writable`，追平前写 `new_frozen`，N-old 重新开放前写 `released`，归档时写 `archived`（归档在移动文件之前写；写不进去就停下，记录保持有效，重跑再写）。`cutover_writer_handoff.frozen` 只在视图显示 `new_frozen` 时为真，也就是只在追平会话活着时，所以被杀、结束或归档的交接都不会被当作冻结证明。
- `sql/reverse-privileges-check.sql` 用 `has_*_privilege` 逐个角色、逐个对象断言，包含从 PUBLIC 继承来的权限。

演练里的证据：
- **PRIV**：T、N-old、S-old 三边断言 0 不符（含 definer 和 `cutover_import_ro`）。实际执行：ro 和 reader 建临时表、writer 改 `users.role`、读密码、删 key、ro 读 `public.users` 都被拒；writer 改 `users.quota` 成功（UPDATE 0）。M3：收紧之前建的应用角色 `fg_app_extra` 在 T 和 N-old 上照样能连、能读全部行、能建临时表。
- **WR**：没有追平会话时，writer 一行都看不到，改范围里的客户也是 UPDATE 0（QA N1）。演练替身开着会话时：writer 改 root、管理员、范围外的客户都是 UPDATE 0，给 root 插 key 被行级安全拒绝，给已导入的 T 用户调 `register_t_user` 被拒，改范围里的客户 UPDATE 1；继承了 writer 的角色也只拿到 writer 的范围（安全 H1b）；三行数据前后不变。
- **N1**：追平中途对 `rollback.sh` 的整个进程树 `kill -9`：一秒内会话消失，`cutover.sh writer-check` 显示 `catchup_session=false`、`frozen=false`、`writer_can_write=false`，writer 一行都看不到、改范围里的客户 UPDATE 0；`STATE_DIR`、证据、临时目录里没有含 DSN 密码的文件；接着 E2 重跑成功。
- **MAP**：N-old 上已有一个叫 `t2a-<T id>` 的用户、T 上把这个客户的 notes 改成 `new-api:<root id>`：替身照样跑通，占名用户和 root 都没变，新客户建成 `t2a-<T id>-<hex>`，靠登记表映射。给 drill1 多加一条用户回执：`rollback.sh` 退出 3，本次范围为空，writer 一行都看不到。
- **E2**：追平替身只用 reader 和 writer 两个角色就跑通了，这就是「只靠这些授权，正常业务回放能成功」的证明。
- **E2q**：缺 key、缺用户、额度偏低、多一个 key，`rollback.sh` 都退出 4，状态 `new_frozen`；核对器的结果只记在日志里。
- **E2d**：T 或 N-old 的库停掉时，退出 5。
- **E2c**：6 种畸形 DSN：在启动工具和核对器之前就被拒（退出 3，`dsn_invalid`）；`STATE_DIR`、`release.log`、证据、临时目录里都没有密码（QA N2）。

- **N3**：在 N-old 的临时副本上，替身每漏掉一个映射项（9 项），或者写了一个 N-old 独有字段（2 项），对账都失败；什么都不漏的对照组通过。
- **E2r**：把 `7fd8690` 钉作追平工具，被覆盖闸门拒绝。
- **E2a**：替身漏掉 key 额度，发布侧逐用户对账失败，`rollback.sh` 退出 4；核对器也退出 1，报 `field=quota reason=permission_expanded`。
- **E2b**：DSN 密码错误时，`rollback.sh` 退出 6，分类 `auth_failed`，落盘文件里没有原始报错；撤掉 SELECT 时，核对器退出 1，报 permission denied。两种情况状态都保持 `new_frozen`。
- **E2**：DSN 正确，核对器连续两次退出 0，两次输出相同，N-old 的逐用户账也不变；回滚完成，重跑返回 0。归档后 N-old 的写入状态是 `archived`，`frozen` 为假，writer 一行都看不到。D、N4、R2 也断言归档后 `frozen` 为假。

**不从备份覆盖。**

### §5.3 对账（G1 / G2，两个来源分别核对）

- **按用户对账**由 gateway 基于导入工具的输出完成：每个用户的余额、key 数、key 状态、过期时间、分组。演练 G2b 也逐用户核对：T 余额 + 开放后 T 上的扣费 = N-old 封存时的 `(quota + aff_quota) / 500000`。
- **发布侧交叉核对**（`reconcile.sh`，只报计数和合计）：
  - N-old → T：
    - 导入用户数 = N-old 未删除用户数
    - 启用的 key 数相同
    - 余额增量 = N-old `(Σquota + Σaff_quota) / 500000`（只有 N-old 账本能抬高余额；S-old 的占位余额不迁）
    - 无负余额；冻结余额、累计充值增量为 0
  - S-old → T：
    - 历史用量条数 = S-old `usage_logs` 条数
    - 去重表、去重归档、计费流水、订阅、支付订单的新增行都为 0（历史不产生新扣费）
  - 身份：T 的管理员数 = S-old 管理员数 + 所有者批准的 N-old 管理员数
  - `users_pw_backup` 在 T 上不存在

## §6 阻塞闸门（`PINS.env` 的 `GATE_*`）

| 闸门 | 负责 | 现状 |
|---|---|---|
| `GATE_IMPORTER` | gateway | 未就绪。正式导入命令（两个来源、来源前缀、历史只作记录、管理员映射）交付后接入 `cutover.sh import`，在隔离演练拿到证据前保持阻塞。演练用 `drill/fake-import.sh` 替身实现了同一契约 |
| `GATE_REVERSE_TOOL` | gateway | 未就绪。`rollback.sh` 的后半段已经接好：覆盖闸门、只有 T 才有的字段的检查、两份对账，再加独立核对器 `7fd8690`。替身演练通过（§5.2；演练 N3、E2r、E2a、E2b、E2）。正式的 `catch-up`（声明 21 个字段覆盖）还没有交付；交付并在演练 E2 上拿到证据之前，这个闸门保持阻塞 |
| `GATE_DESKTOP` | gateway + 桌面 | 桌面登录全部端点在 sub2api 上尚无实现；`/api/v1/settings/public` 字段不兼容（ROUTES §4、§5） |
| `GATE_PUBLIC_PRICING` | gateway + web | `/api/pricing`、`/api/status` 无契约 |
| `GATE_WEB_AUTH` | web + gateway | 首页 / fg-auth 改接 T 未交付；T 的注册行为须与现网一致（ROUTES #13） |
| `GATE_OAUTH_CALLBACK` | gateway + 所有者 | T 的 OAuth 回调契约未验；控制台新增回调由所有者操作（§4.5） |
| `GATE_PRICE_POLICY` | 所有者 | opus-5、sonnet-5、sonnet-5-5、mythos-5-2、sonnet-4-6 在 new-api 没有价格配置，现在走默认倍率 37.5；T 上的价格政策待定 |
| `GATE_LIMITED_KEYS` | gateway | 当前有限额 key 为 0，开窗时复查 |

## §7 切流步骤（阶段 4，仅在通知后）

在主机的 staging 目录（`/home/ubuntu/staging/sub2api-cutover/`）进行。传入的只有本目录的已审阅制品和 gateway 的制品。状态目录 `$STATE_DIR`，发布日志 `$STATE_DIR/release.log`。

| 步 | 命令 | 判定 |
|---|---|---|
| 0a | 复制 `PINS.env`；`sha256sum -c artifacts.sha256`；在 conf.d 安装 `fluxgate-limits.conf`；放好 snippets（含 `fluxgate-sub2api-rootapi.conf`）和 `sites-available/fluxgate.{maintenance,sub2api,pre-cutover}`、`pool.{maintenance,hardened,pre-cutover}`（pre-cutover 是当前文件的副本）；`nginx -t`。**不启用**任何指向 18090 的站点 | 通过 |
| 0b | 起 T：`/home/ubuntu/sub2api-t/` 放 `docker-compose.yml` 和 `.env`（0600，键名见 `target/.env.example`，值在主机上现生成）；`docker compose -p fluxgate-sub2api-t up -d` | `docker port sub2api-t` 只有 `127.0.0.1:18090`；健康 |
| 0c | 经 SSH 隧道（`ssh -N -L 18090:127.0.0.1:18090 fluxgate`）登录 T 的管理端：**所有者本人**完成管理员合规确认（release 不代为确认）；在 T 上重新授权上游账号（§4.6）；不开支付、不建优惠码 | 所有者确认；T 无业务数据 |
| 0d | 外部探测（§4.4） | 全部不通 |
| 1 | `cutover.sh handover`（或按 preflight、freeze、drain、backup、import、verify、open 逐步执行） | 每一阶段的判定见 §4.2；任一失败就停在当前状态，修复后重跑同一命令 |
| 2 | `cutover.sh status` | `state=new_writable`，一条交接记录 |
| 3 | `sh tools/deploy-check/cutover-urls.sh https://fluxgate.tech https://sub2api.fluxgate.tech --resolve fluxgate.tech:443:127.0.0.1 --resolve sub2api.fluxgate.tech:443:127.0.0.1` | 全部 ok（`cutover-urls.tsv` 的全部行，含管理域名；路由演练，契约另验） |
| 4 | §11 冒烟、§12 网站检查 | 全部通过 |

**N-old 和 S-old 退役**分阶段进行：
1. 窗口内只做封存：`restart=no`、已停止。镜像、卷、`.env`、数据库容器**全部保留**，直到回滚窗口结束。
2. 窗口结束、所有者确认后，再停它们的数据库和 Redis。
3. 删除需要所有者另行决定。备份不删。

## §8 备份与保管

| 项 | 规则 |
|---|---|
| 位置 | `/home/ubuntu/backups/pre-sub2api-<label>.XXXX/`（`mktemp` 生成），在 web 目录和 compose 目录之外 |
| 权限 | 目录 0700，文件 0600，属主 ubuntu |
| 加密 | **只保留 gpg 密文**，加密给 `PIN_BACKUP_KEY_FPR`（公钥 `backup-pubkey.asc`），使用临时 GNUPGHOME；明文从不落盘 |
| 解密 | 只允许管道直接喂给 `pg_restore`（`gpg -d … \| pg_restore …`），**不生成明文 dump 文件** |
| 私钥 | 不在生产主机上；不和备份放在同一台机器或同一目录。保管人和位置由所有者决定（§9） |
| 一致性 | `--serializable-deferrable`，dump 前后业务计数逐行相同 |
| 证据 | MANIFEST：UTC 时间、大小、密文和明文 sha256、指纹、一致性 |
| 恢复演练 | 只在 F: 盘：`restore-drill.sh`，`--internal` 网络、无端口、无出网；每次记录网络配置；退出时（包括出错和中断）由 trap 删除演练容器、它的匿名卷和网络，并在 stderr 记录销毁时间（安全 L10）；演练数据目录用完销毁并记录（路径、时间、方式）。S-old 的恢复只在内部无出网网络上做（RESTORE-S-OLD.md） |
| 保留 | 所有备份都是受保护的回滚备份。建议保留到回滚窗口结束后 30 天，**所有者决定** |
| 日志 | access.log 不记查询串；error.log 里上游错误的请求行可能带查询串，接受为残余风险（§4.8，L7） |
| 销毁 | 到期后由所有者批准：主机副本 `shred -u`，F: 副本删除，在发布日志记一行（文件名、sha256、时间、批准人）。本任务**不删除任何备份** |

已完成的一次（r1）：`/home/ubuntu/backups/pre-sub2api-r1.J1epCdVp/`，数据见 REHEARSAL.md §1。

## §9 需要所有者决定的事项

1. **T 的管理员合规确认**（`admin_compliance_acknowledgement`，v2026.06.10）：须所有者本人在 T 上确认，release 不代为接受。演练里用的是只限演练的 fixture。
2. **法律文本和责任主体**：现网 `/user-agreement` `/privacy-policy` 是空壳（接口返回空串）；T 的协议页内容、`documentId` 和责任主体待定（ROUTES #37）。
3. **备份私钥保管**：保管人、位置（不与备份同机同目录）；备份保留期和销毁时间。
4. 管理域名 IP 白名单（§0 第 7 项，安全 L8）：运维入口实际只有一个稳定出口 IP（ROUTES §2），是否固定、填哪些地址。样例 `nginx/fluxgate-admin-allow.conf.example`，后门是 SSH 隧道。
5. 价格政策（`GATE_PRICE_POLICY`）。现网页面显示的「比官方贵」百分比（opus-5 为 1541.5%）也请确认。
6. S-old 的占位余额（管理员 Σ 1,000,994.63）不迁入 T；S-old 上游凭据和 S-old 一次性管理员密码是否轮换（G7）。
7. `/home/ubuntu/backups/` 下的两个 0664 文件（`test-users-*.csv`、`options-pre-oidc-*.sql`）：是否 chmod 0600。**未改动。**
8. docker 日志轮转（现在没有）。S-old 日志里有一次性管理员密码，是否清理日志。
9. **已决定**：PR #11。所有者 2026-12-21 选「要，另开一次发布」，由另一个发布事项处理（候选需重做基线：843cd08 加 PR40）。**本次切流不带 PR #11**。
10. **已决定**：测试身份（所有者 2026-12-21）。
    - 切流后的线上冒烟只用一枚短期专用测试 key：真实模型请求最多 1 次，总费用上限人民币 1 元；不做真实支付或充值。
    - 前提：平台能强制执行这个上限；凭据受限交接；用完吊销。
    - 登录验收另外已授权过一次临时测试账号（id 33，已停用）。
    - 冒烟口径见 §11。
11. sub2api 自带 CSP 放行的第三方脚本域（cloudflare、alicdn、腾讯验证码、stripe、airwallex）：是否收紧（gateway 改）。
12. 注册策略：T 默认照现网（开放、密码 + Google）；如要改变，所有者决定。
13. Google 控制台回调的新增和最终删除旧地址（§4.5）。
14. 支付：确认外部支付平台后台没有指向 new-api 回调的配置。
15. 遗留容器 `no11-wallet-66b2` 的处理。
16. **HSTS**（安全 L6）：fluxgate.tech 和管理域名现在都不发 `Strict-Transport-Security`。是否启用、`max-age` 多长、是否带 `includeSubDomains`（会影响所有子域）由所有者决定；启用后很难撤回。
17. 备份密文和私钥同处一台工作站（安全 M2）：由所有者处理，release 不动这些文件。
18. **生产库上的只读视图和角色**：这些都是对封存库的写操作，须所有者批准后在窗口前做，并记入发布日志。
    - 导入用的 `cutover_import_ro`（`drill/import-ro-role.sql`），建在 N-old 和 S-old 上；
    - 反向核对用的 `cutover_ro` 视图和 `cutover_reverse_ro` 角色（`sql/reverse-source-t.sql`、`sql/reverse-source-nold.sql` 加上 `sql/cutover-n3-interface.sql`），建在 T 和 N-old 上；
    - 追平工具读 T 用的 `cutover_catchup_ro`，以及写 N-old 用的 `cutover_reverse_writer`（列级授权）；
    - N-old 上的 `cutover_reverse_definer`（NOLOGIN）、两个 SECURITY DEFINER 函数、`reverse_scope` 和 `reverse_registered` 两张表，以及 `users`、`tokens`、`logs` 上的**行级安全**（§5.2）。行级安全不强制，表所有者和超级用户不受影响，其他角色有放行策略；但这是对 N-old 生产表的结构变更，要所有者批准；
    - 从 PUBLIC 收回数据库的 TEMPORARY、CREATE 和 schema public 的 CREATE（CONNECT、USAGE、EXECUTE 不动）。现有登录角色原来从 PUBLIC 拿到的这几项先显式授给它们，有任何一个角色会少一项就整步回滚。apply 前先看 `other_login_roles` 行，由所有者确认；
    - 导入角色 `cutover_import_ro` 只按**列白名单**授权（安全 M2b；N-old：`users` 和 `tokens` 的列出的列、两个登录资格视图；S-old：`users` 和 `usage_logs` 的列出的列）。`users.setting`（webhook 密钥、gotify 令牌、bark 地址）、第三方登录 id、`stripe_customer`、`remark`、`usage_logs` 的 IP、UA、会话 id 都不在白名单里。gateway 正式导入要读哪些列以它的工具为准，扩大白名单由所有者决定；只能读视图的角色需要 gateway 提供导入视图，由所有者和 gateway 决定。
    - **行级安全和备份**（安全 M3b）：开了行级安全以后，不是表所有者、不是超级用户、也没有 BYPASSRLS 的角色，用普通 `pg_dump` 导出 `users`、`tokens`、`logs` 会报错（`query would be affected by row-level security policy`），要加 `--enable-row-security`。release 自己的 `scripts/backup-db.sh` 用 `root`（超级用户、表所有者），不受影响。apply 输出的 `other_login_roles` 列出其他登录角色，其中做备份或导出的，所有者要决定给它加 `--enable-row-security` 还是 BYPASSRLS。NOLOGIN 组角色现在也比对并保留（QA N5）；PUBLIC 那一步报错时只撤销那一步，之前的变更会留下（文件可重跑）；
    - **谁来执行**（安全 info）：`sql/reverse-source-nold.sql` 不需要超级用户。N-old 的数据库和 `users`、`tokens`、`logs` 表的所有者，加上 CREATEROLE（并且是默认的 INHERIT），就能执行，可重跑（演练 scratch：`reports/nonsuper-owner-scratch.log`）。超级用户才能改的 SUPERUSER、BYPASSRLS、REPLICATION 属性，非超级用户执行时只检查，有就停下。把两个函数交给 definer 时，执行者临时成为 definer 的成员，definer 临时拿 cutover_ro 的 CREATE，函数授权做完马上收回。
    
    密码不入库、不进报告，只放在 0600 的 `PIN_REVERSE_ENV_FILE` 里。
19. **MCP**（安全 N2）：`/.well-known/oauth-*` 在两个域名上都返回 404，所以 sub2api 的 MCP OAuth 发现不能用。`/api/v1/mcp` 本身仍然开放：要认证，限流是 `fg_api`，加上 sub2api 自己的 600 次/分钟。
    - 不打算用 MCP：可以在两个域名上关掉 `/api/v1/mcp`。
    - 要用：需要放开 `.well-known`。
    
    由所有者决定，release 不改。
20. **反向追平覆盖不到的内容**（安全 N3）：开放期间如果在 T 上改了只有 T 才有的字段（并发、RPM、专属分组、订阅、平台额度、key 黑名单和 5h/1d/7d 限额），回滚会拒绝（§5.2 第 2 步）。管理员映射（`APPROVED_NOLD_ADMINS`）也要等所有者决定。现在的做法：回执指向 N-old 管理员或 root 的 T 用户不进入追平范围（§5.2 第 2a 步），它们在 T 上有变化时回滚停下（退出码 4）。回执已和 gateway 对齐（QA L4）：用户和 key 回执的 `source_instance` 都是 `new-api`，key 回执的 `entity_type` 只能是 `key`（`source_id` = N-old `tokens.id`，`target_id` = T `api_keys.id`）；其他类型、重复、跨账号、开放前的 key 缺回执，都拒绝整批（§5.2 第 2a 步，演练 MAP）。目标唯一约束由 gateway 的 253 迁移负责。管理员映射仍待所有者决定。

## §10 方案：新建独立实例 T（唯一方案）

coco 和 gateway 已定：只走新实例方案。

### §10.1 不采用「把 N-old 导入现网 S-old 库」的原因

- S-old 的管理域名 `/v1` 现在对外开放。导入后的 key 立刻在 S-old 生效，会形成两个网关同时在线，违反单一写入方。
- S-old 的管理员占位余额和 485 条用量会和导入数据混在一张表里，对账要靠「扣掉导入前余额」推算，不能分来源证明。
- 导入失败或回滚时要从 S-old 里摘掉导入数据，等于在生产库上做反向删除，风险高；T 方案回滚只需停掉 T，S-old 原样保留。
- 无法证明开放前「外部不可达、无业务写入」：S-old 在导入前后一直对外服务。

### §10.2 源快照

backup 阶段（§4.2）在两个来源都封存后记录 `source-snapshot.txt`：两份 dump 的 hash 和一致性、两份封存水位的 sha256 和关键合计。导入、对账和回滚核对都以这两份封存水位为准。

### §10.3 S-old 的内容怎么处理（RESTORE-S-OLD.md 有完整清单）

| S-old 内容 | 处理 |
|---|---|
| 管理员（1 个） | 身份保留：T 用同一管理员邮箱初始化自己的管理员（新密码、T 自己的 JWT 密钥）；合规确认由所有者在 T 上重做 |
| 管理员占位余额（Σ 1,000,994.63） | **不迁**。单列给所有者（§9-6），不进入任何对账合计 |
| 上游账号（1 个，anthropic OAuth）、代理、分组 | 不复制凭据；在 T 上重新授权并重建分组（§4.6）。分组和倍率以 T 上的配置为准 |
| 485 条历史用量（Σ actual_cost 5.369078） | 导入为记录，`request_id` 前缀 `s2a-old:`，挂在 T 管理员名下的一个停用的历史 key 上；不改余额，不写去重和计费流水（G2） |
| channel 1 用的 key（N-old → S-old） | 不迁。切流后 `/v1` 直接由 T 承接，这条依赖随 N-old 一起退役 |
| `users_pw_backup`（1 行，bcrypt） | **已排除**，不读不迁 |
| Redis（332 个键） | 不迁。在途预扣和并发槽在 drain 时必须为 0；其余是缓存 |
| `/app/data`（`model_pricing.json` 627,518 B）、`config.yaml` | 不迁；T 用候选镜像自带的价格文件和自己的配置（价格政策见 `GATE_PRICE_POLICY`） |

N-old 的用户、key、余额全部来自 N-old 账本；**同一笔钱不会被记两次**：历史用量不扣费，余额只按 N-old 封存时的账本导入，开放后的扣费只发生在 T 上（演练 H1 证明两边 `request_id` 交集为空，G2b 逐用户核对）。

### §10.4 主机资源（只读核对，2026-12-21）

- AWS EC2 t3.medium：2 vCPU、3.8 GiB 内存、无交换分区、磁盘剩余 67 GB。
- 现有 6 个容器合计约 210 MiB；可用内存 2.9 GB。sar 9 天峰值：内存 ≤ 14.3%，CPU ≤ 6.7%；0 次 OOM。
- T 的估算：与 S-old 同构（应用 + postgres + redis）。现网 S-old 三个容器合计约 125 MiB，演练中 T 的数据库和 Redis 约 56 MiB。切流窗口内 N-old、S-old、T 同时存在，合计仍低于 400 MiB。T 镜像约 276 MB 磁盘。
- 结论：**现有主机足够，不需要购买资源**。如果以后要加余量，选项是升级到 t3.large（8 GiB），价格未在本任务核实，由所有者决定。

### §10.5 恢复演练证据

- 两库加密备份 r1 在 F: 盘的隔离网络上恢复，计数完全一致，演练容器已销毁（REHEARSAL.md §1）。
- S-old 的恢复顺序、外键、例外项和核对方法见 RESTORE-S-OLD.md。
- 交接 / 回滚演练（T 方案）见 REHEARSAL.md §2。

## §11 冒烟清单

口径按所有者 2026-12-21 的决定（§9-10）。

**测试身份**：
- 一枚短期专用测试 key，挂在专用测试用户上。
- 凭据受限交接：放在仅限当前用户访问的文件里，不写进消息、报告或 PR。
- 冒烟结束立即吊销，并在发布日志记吊销时间。

**前提，先核对，任一不满足就不发真实请求**：
- 平台能强制执行费用上限：测试用户余额或 key 额度不超过人民币 1 元等值，超出时请求被拒，而不是透支。
- key 设了到期时间。

**允许**：
- 用测试 key 调 `/v1/models` 和 `/v1beta` 列表（不计费）。
- **至多 1 次**最小的真实模型请求 `/v1/messages`，核对扣费 = 价格 × token，总费用不超过人民币 1 元。
- 只读查看测试用户的余额和用量。
- 登录验收只用已授权的临时测试账号（id 33）。它现已停用，启用前要先请所有者确认，不另建账号。

**禁止**：
- 真实支付或充值
- 兑换码
- 第 2 次及以后的真实模型请求
- 修改其他用户
- 管理端批量操作
- 压测

`cutover-urls.sh` 还会核对 `cutover-urls.tsv` 里两个域名的全部网址：旧接口和 new-api 管理接口 404、根路径模型接口 404、管理域名白名单、待定接口 503、支付回调 503、跳转目标、CSP 头。这只证明路由（「路由演练通过，契约未验」）。

## §12 网站检查（web/ 迁到 sub2api 之后）

- 静态页 `/`、`/models.html`、`/docs.html`：200，sha256 等于钉死的制品。
- `/plaza/*`、`/brand/*`、`/download/*`：200 或 206，安装包 sha256 等于 `SHA256SUMS.txt`。
- 首页不再请求 `/api/status`、`/api/user/*`。gate 和 fg-auth 要等 `GATE_WEB_AUTH` 关闭后才切到新版本（ROUTES #1）。
- 无头浏览器打开 `/`、`/models.html`、`/login`：控制台无 CSP 报错，模型数与价格接口一致。
- 访问日志里没有查询串。

## §13 安全验收清单对照

| # | 项 | 覆盖 | 证据 |
|---|---|---|---|
| 1 | 手册与演练记录 | 本文件 + REHEARSAL.md | 演练第 28 轮（T 方案，40/40，证据 `drill/evidence/run28-*`）；第 24 轮（39/39）、第 19 轮（31/31）保留作历史 |
| 2 | 加密备份、0600、位置、保留与销毁、保管 | §8，`backup-db.sh` | r1 MANIFEST；保留期和私钥保管**待所有者** |
| 3 | 新 nginx：不代理 3000、网址清单断言、日志无查询串、`limit_req`、CSP、扩展 deploy-check；根路径模型 API 关闭、管理域名白名单（M1） | `nginx/*`，`tools/deploy-check/check.sh`，`cutover-urls.sh`，§4.8 | 演练 C、F、G、G2、H；deploy-check。CSP 由 sub2api 下发，第三方域待定（§9-11），HSTS 待定（§9-16） |
| 4 | compose 密钥必填、URL allowlist 开启 | `target/docker-compose.yml` 全部 `${T_*:?}`、allowlist 固定为 true；preflight 第 5 步（只记长度、0600） | deploy-check 缺任一密钥都渲染失败 |
| 5 | 现网事实只读核对 | BASELINE.md、ROUTES.md §6 | 阶段 1 报告 |
| 6 | 支付和 OAuth 回调的变更与回滚 | §4.5 | Google 控制台改动**需所有者** |
| 7 | web/ 迁移后的网站检查 | §12 | — |
| 8 | 现有 sub2api 实例的处理 | §10（T 方案，S-old 封存保留） | — |
| 9 | 导出前冻结写入（BATCH_UPDATE 刷盘、Redis 在途为 0） | §4.2，`drain-proof.sh`，`redis_inflight_keys` | 演练 B、H1 |
| 10 | 窗口内只有一个网关写余额 | §4.1 状态机，`rollback.sh` 守卫（含内容指纹） | 演练 H1、D、L1、E、L2、L3 |
| 11 | 发布日志 | `$STATE_DIR/release.log`（每一步 UTC 时间戳）+ §14 | 演练证据 `drill/evidence/` |
| G4 | T 开放前不可达 | §4.4，`t_isolated`，deploy-check | 演练 G4 |
| G5 | 单向状态机、重跑只有一条记录、`request_id` 交集为空 | §4.1 | 演练 H1 |
| G6 | 回滚状态机 + 反向追平 | §5，§4.7，`REVERSE-SOURCE-CONTRACT.md` | 演练 D、E、N3T、N3、E2r、E2a、E2b、E2（替身追平 + gateway 核对器 `7fd8690`）、N4、N6；正式追平工具**待 gateway** |
| N1 | fluxgate.tech 改白名单，路由清单和变异测试 | §4.8，`check.sh`、`route-inventory.sh`、`route-mutation-test.sh` | deploy-check 通过；四种变异和四个负例都被拦住；演练 C |
| N2 | MCP | §9-19 | 待所有者 |
| N3 | 回滚对账覆盖 key 额度、分组、IP 白名单、自定义 key、吊销；只有 T 才有的字段变了就拒绝 | §5.2，`sql/*-user-ledger.sql`、`sql/*-user-fixed.sql`、`reverse-reconcile.sh` | 演练 N3T、N3、E2a |
| N4 | 归档前被杀：重跑补归档；preflight 拒绝还在的交接记录 | §5.1 第 7 步 | 演练 N4 |
| R1 | 站点的转发范围按 `nginx -T` 的实际配置核对；静态检查不认注释；三种绕过写法都被拦住 | §4.8，`check.sh`、`nginx-scope.awk`、`cutover-proxy-scope.txt` | deploy-check：两种配置都与清单一致，四个变异都被拦住 |
| R2 | 先移文件、最后改名记录；preflight 拒绝残留文件，重跑 rollback 会归档它们 | §5.1 第 7 步 | 演练 R2（在两步之间真的 kill） |
| R3 | Redis 读不到就是未知：drain、open、回滚都停下 | §5.1 第 3 步，`lib.sh` | 演练 R3、R3d、R3o |
| V1–V4 | 登录资格视图：停用或软删的账号不能算 OAuth 可用；TOTP 和密码为 NULL 时结果也是 NULL；加版本标记和接口视图；导入角色只能读视图 | §2，`REVERSE-SOURCE-CONTRACT.md` §6 | CI 和本地都跑 `source-auth-state-test.sh`（逐值比对）；演练 AV |
| N5 / L11 / M2 | 只授予 SELECT 的来源角色；按白名单授权，不能读密码、令牌和第二因素 | §2，`drill/import-ro-role.sql` | 演练 RO、PRIV（三边）、AV；生产角色待所有者（§9-18）；只能读视图需要 gateway 的导入视图 |
| H1 | writer 只能写本次交接范围里的客户，碰不到 root、管理员和范围外的用户 | §5.2，`sql/reverse-source-nold.sql`（行级安全、definer 函数） | 演练 WR、PRIV |
| H2 | 只按回执和登记表的 id 映射；缺失、重复、冲突就整批拒绝 | §5.2 第 2a 步，`lib.sh` `reverse_scope_write` | 演练 MAP、N3、E2 |
| M1 / (a) / QA N2 | 先校验 DSN；原始输出只经过内存里的分类器，不落盘；落盘只有白名单行和固定分类 | §5.2 | 演练 E2c（6 种 DSN，工具启动前拒绝）、E2b、N1；CI 断言 `rollback.sh` 没有 `mktemp` |
| QA N1 | 写入范围和 `frozen` 只在发布侧追平会话（advisory lock）活着时存在；重开 N-old 前写 `released`；`cutover.sh writer-check` | §5.2，`lib.sh`、`sql/reverse-source-nold.sql` | 演练 N1（`kill -9` 进程树）、WR |
| QA N4 | 导入角色没有 TEMPORARY（来源库从 PUBLIC 收回，按 M3 的办法保留其他角色） | `drill/import-ro-role.sql` | 演练 RO、PRIV |
| M3 / QA N5 | 收紧 PUBLIC 不让其他角色失去访问：登录角色、NOLOGIN 组角色、非发布侧的 `cutover_*` 角色都比对；快照原子写入 | §5.2，§9-18 | 演练 PRIV（`fg_app_extra`、`fg_group_extra`、`cutover_gw_extra`） |
| M4 / (b) | 写入状态绑定当前交接 id，回滚和归档后 `frozen` 为假 | §5.2，`lib.sh` `nold_writer_state` | 演练 WR、E2、D、N4、R2 |
| N6 | 封存 T 前排空 Redis 在途键和 usage worker | §5.1 第 3 步 | 演练 N6 |
| L7 | error_log 的请求行带查询串 | §4.8 | 部分接受（上游错误、413、open() failed） |
| G7 | 开放后管理域名指向 T，S-old 停用，凭据轮换由所有者定 | §2 ROUTES，§4.6 | 演练 G7 |

## §14 发布日志

| UTC | 事项 | 结果 | 证据 |
|---|---|---|---|
| 2026-12-21T12:12:45Z | PR #30 网站发布（`ca0cb5a`） | 成功；3 个关键文件线上 sha256 与制品一致 | 备份 `/home/ubuntu/backups/pre-pr30-site.BtYW0uz6` |
| 2026-12-21T12:23:09Z | 两库加密备份 r1 | 成功，`consistent=yes` | `/home/ubuntu/backups/pre-sub2api-r1.J1epCdVp/MANIFEST` |
| 2026-12-21T12:28:49Z | F: 隔离恢复演练 | 计数完全一致，演练容器已销毁 | REHEARSAL.md §1 |
| 2026-12-21T13:20:05Z | 演练第 8 轮（旧方案：导入现网 S-old 库） | 11/11 通过；方案已被否决，保留作历史 | `drill/evidence/run8-*` |
| 2026-12-21T16:18:05Z | 演练第 12 轮（T 方案：交接中途 kill 后重跑、两轮回滚） | 14/14 通过（此前记成 15/15 是笔误：该轮共 14 个实验，`run12-results.txt` 14 行）；演练数据于 16:19:02Z 销毁 | `drill/evidence/run12-*` |
| 2026-12-21T17:24Z | 演练第 13、14 轮（安全复核修复后） | 第 13 轮无效（未重生成 `artifacts.sha256`，preflight 拒绝）；第 14 轮 18/19（E2 检查顺序问题，回滚本身正确） | `F:\fluxgate-build-tmp\cutover-95\reports\run13-*`、`run14-*`（不入库） |
| 2026-12-21T17:23:50Z | 演练第 15 轮（T 方案 + 安全复核 M1、M3、L1–L11、I1c） | 19/19 通过；演练数据于 17:25:33Z 销毁。之后改了 `reverse.done` 的字段名（gitleaks），证据改用第 16 轮 | 不入库 |
| 2026-12-21T17:35:06Z | 演练第 16 轮（同上，提交时的脚本） | 19/19 通过；演练数据于 17:36:26Z 销毁，残留网络和 nginx 日志于 17:36:37Z 删除 | `drill/evidence/run16-*` |
| 2026-12-21 | 安全复核 M1 只读核对（生产 14 天日志，只看汇总） | 根路径模型接口 0 次成功的外部调用；43 次 2xx 全是扫描器拿到 SPA 兜底页；S-old 485 条用量全部来自 `/v1/messages` | `F:\fluxgate-build-tmp\cutover-95\reports\m1-root-paths-summary.md`（不入库） |
| 2026-12-21T18:44:37Z | 演练第 17 轮（安全第二轮 N1–N6，并接入 gateway 核对器 `7fd8690`） | 26/27：N6 行为正确，断言的 grep 有误 | 不入库 |
| 2026-12-21T19:04:52Z | 演练第 18 轮（QA、gateway 的权限复核：列级 writer、PUBLIC 收回、退出码分类、脱敏） | 26/31：PRIV 和 E2a 的断言或顺序有误，脚本行为正确 | 不入库 |
| 2026-12-21T19:18:09Z | 演练第 19 轮（同上，提交时的脚本） | 31/31 通过；演练数据于 19:18:49Z 销毁 | `drill/evidence/run19-*` |
| 2026-12-21T22:31:06Z | 演练第 22 轮（PR #45 第三轮：R1–R3、V1–V4、QA H1/H2/M1–M4、coco/gateway (a)(b)） | 32/39：演练库 id 1 是普通客户，「排除 id 1」挡住了它的追平；改为按角色排除 | 不入库 |
| 2026-12-21T22:56:05Z | 演练第 23 轮（同上） | 37/39：映射被拒后 writer 仍看得到登记的客户（已收紧）；AV 断言过时 | 不入库 |
| 2026-12-21T23:20:33Z | 演练第 24 轮（同上，提交时的脚本） | 39/39 通过；演练数据于 23:21:12Z 销毁 | `drill/evidence/run24-*` |
| 2026-12-22T00:35Z | 演练第 25、26 轮（PR #45 第四轮：L4 key 回执；安全第 12 节 R1b/R1c/H1b/H2b/M2b/M3b） | 第 25 轮只验 L4，全部通过；第 26 轮 39/39 | 不入库 |
| 2026-12-22T01:16:35Z | 演练第 27 轮（再加 QA N1–N5） | 39/40：RO 的 N4 断言先撞上会话默认只读，测到的不是权限；已改 | 不入库 |
| 2026-12-22T01:43:05Z | 演练第 28 轮（同上，提交时的脚本） | 40/40 通过；演练数据于 01:44:12Z 销毁 | `drill/evidence/run28-*` |
| — | 用 gateway 真实追平工具做回滚 | **待定**：还没有通过 QA 的 PR 35 版本（`7fd8690`、`d7655f0` 都没过）；`7fd8690` 只作为可选核对器接入 | — |
| — | 阶段 4 生产切流 | **未执行**，等待通知 | — |
