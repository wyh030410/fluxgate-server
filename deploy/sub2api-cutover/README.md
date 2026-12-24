> Owner labels in this file predate the 2026-12-22 decision-record correction; see deploy/sub2api/PLAN.md §19.
# sub2api 切流手册（new-api → 新建的独立 sub2api 实例 T）

> **所有者于 2026-12-22 决定全新部署（老用户、老 key、余额都不导入，切回旧网关不补账）：本手册、`scripts/`、`drill/`、`sql/`、`target/` 以及搁置的 PR #45 的增补仅为历史记录，不在新部署流程内；`nginx/` 继续使用。**
> **2026-12-22 起的新方案见 [`deploy/sub2api/PLAN.md`](../sub2api/PLAN.md)。** `backup-pubkey.asc` 已停用（内容是停用说明，不是密钥），旧切换脚本因此不能运行。 本目录的 `nginx/` 继续使用，由 deploy-check 检查。反向追平、handover、对账脚本和 `target/` 属于旧切换方案，不再使用，作为历史保留；是否删除要业主确认，并在以后单独的 PR 里做。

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
| `scripts/` | `cutover.sh`（分阶段、可续跑）、`drain-proof.sh`、`backup-db.sh`、`restore-drill.sh`、`reconcile.sh`、`rollback.sh`、`switch-site.sh`、`publish-client.sh`（发布和撤下 `/client/` 的 Windows 客户端）、`lib.sh` |
| `nginx/` | 候选 nginx：`fluxgate-sub2api.conf`（切流后）、`fluxgate-maintenance.conf`（冻结）、`pool.hardened.conf` / `pool.maintenance.conf`（管理域名）、`fluxgate-limits.conf`、snippets（含 `fluxgate-sub2api-rootapi.conf`）、`fluxgate-admin-allow.conf.example` |
| `sql/` | 只输出计数、合计和内容指纹（md5）的对账 SQL，以及回滚后半段的逐用户账（邮箱只以 md5 出现），不输出行和个人信息 |
| `drill/` | 本地隔离演练（compose、种子数据、导入替身 `fake-import.sh`、反向追平替身 `fake-reverse.sh`、`run-drill.sh`、脱敏证据） |
| `PINS.env.example` | 发布时钉死的提交号、镜像、导入工具 hash、阻塞闸门 |
| `baseline/live-files.sha256` | 现网 nginx 和静态文件 hash，preflight 时复核 |
| `artifacts.sha256` | 本目录候选文件的 hash，preflight 时复核；`tools/deploy-check/check.sh` 也会检查 |
| `backup-pubkey.asc` | **已停用，不得使用**（2026-12-22，安全复核）：文件内容换成了停用说明，旧公钥只留在 git 历史里；`scripts/cutover.sh` 导入它会失败，所以旧脚本不能再运行。新栈的备份加密到业主的密钥（`deploy/sub2api/PLAN.md` §4） |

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
  - 如果 gateway 的正式工具改用独立的只读数据库角色，需要在两个来源库上建角色，这是对封存库的写操作，须所有者批准后在窗口前做，并在发布日志记录。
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
| 桌面 `/oauth/desktop/authorize` | new-api | 200 静态停用提示页（临时，切换日 + 30 天删除） | 200 静态停用提示页 | 切回即恢复 |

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
- **反向追平工具未就绪是切流的阻塞项**（`GATE_REVERSE_TOOL`）。`rollback.sh` 的接入已完成（§5.2）：钉住 `PIN_REVERSE_TOOL_PATH` 和 `PIN_REVERSE_TOOL_SHA256` 就会调用，演练 E2 用替身跑通。正式工具交付时补：提交号和 sha256；事件 ID 规则；回放顺序；幂等证明；在演练 E2 上的运行记录。

### §4.8 切流后对外开放的路径（安全 M1、L5、L6、L7）

sub2api 0.2.26 除了 `/v1`、`/v1beta` 以外，还在根路径注册了一批模型接口（`routes/gateway.go` 的 rootRoute 别名、`/v3` 和 `/api/v3` 前缀、`/backend-api/codex`、`/antigravity`，`routes/mcp.go` 的 `/.well-known/oauth-*`）。2026-12-21 只读核对生产最近 14 天（nginx 访问日志和 S-old 的 http.access 日志，只看汇总）：这些路径**没有一次成功的外部调用**。S-old 14 天 485 条用量全部来自 `/v1/messages`；nginx 的 43 次 2xx 全是扫描器探测（`/v3/.env`、`/live/.env`、`.../cache.php` 等）拿到的 SPA 兜底页。所以直接关闭，不需要所有者决定：
- **fluxgate.tech**（`fluxgate-sub2api.conf`）：snippet `fluxgate-sub2api-rootapi.conf` 对这些前缀返回 404 JSON；`/api/v3` 由 `/api/` 兜底返回 404。公开的模型 API 只有 `/v1/`、`/v1beta/`，都套 `fg_api` 限流。
- **管理域名**（`pool.hardened.conf`）改成**白名单**：只把 `/api/v1/`（auth 套 `fg_auth`、admin 套 `fg_admin`、其余套 `fg_api`）、`/setup/status`、`/health`、`/assets/`、根目录静态文件和 SPA 的客户端路由转给 T；SPA 路由转发时路径改写成 `/`（不带参数），T 的任何网关处理器都匹配不到。其余一律 404，包括 `/v1`、`/v1beta`、全部根路径模型接口和扫描路径。
- `tools/deploy-check/check.sh` 从 `src/sub2api` 源码读出根路径路由和前端路由：任何根路径路由没被 rootapi 关闭、任何 SPA 路由不在管理域名白名单里、或者二者冲突，都会失败。换 sub2api 版本时这一步会提示更新（ROUTES §5）。`cutover-urls.tsv` 两个域名各有这些路径的行（演练 C）。
- **CSP**（L6）：由 sub2api 自己下发 nonce CSP，nginx 不隐藏它；`cutover-urls.tsv` 在两个域名上断言 `Content-Security-Policy` 头带 nonce。fluxgate.tech 控制台的 `location /` 另加第二条强制 CSP（按来源放行脚本，2026-12-22 安全复核第 4 项，PLAN §15），deploy-check 按整行断言；管理域名不加。HSTS 由所有者决定（§9-16）。
- **error_log 与查询串**（L7）：nginx 没有办法去掉 error_log 请求行里的参数。`limit_req_log_level warn` 让限流拒绝在默认的 error 级别下不写 error_log（最常见的情况）；上游错误（连 T 失败或超时）仍会以 error 级别写入带查询串的请求行，**这是接受的残余风险**：error.log 是 0640 `www-data:adm`，随 access.log 轮转。演练 F 同时检查 access.log 和 error.log 里没有 CANARY。
- **日志轮转**（L5）：T 的三个容器都用 json-file，`max-size 20m`、`max-file 5`（每个容器最多约 100 MB），deploy-check 断言。

## §5 回滚

`scripts/rollback.sh` 在发布锁内运行。它接受 `new_writable`、`new_frozen`、`old_frozen` 三种状态；`old_writable` 下什么也不做。

### §5.1 直接回滚（T 没有业务写入）

1. 两个站点切到维护配置，等生效。状态 `new_writable → new_frozen`。
2. 守卫：用开放水位 `t-open-watermark.txt` 和此刻的水位比对 T 的业务表：用户、key、用量、计费、支付、订阅、兑换、身份、幂等等，以及全部合计。水位里还有**内容指纹**（安全 L1，`sql/sub2api-counts.sql`）：对 users（状态、邮箱、密码哈希、余额、角色、并发等）、api_keys（状态、额度、已用、到期、分组、IP 名单）、groups、accounts（配置和凭据的哈希，不含运行时调度字段）、user_subscriptions、user_allowed_groups 各算一个 md5。所以计数和合计不变的改动（例如在 T 上封禁一个用户、改 key 到期、两笔方向相反的余额调整）也会被看到。只在登录或读取时变化的列（`last_login_at`、`last_used_at`、`updated_at`）不计入，登录不会挡住回滚。基线缺失或为空时直接拒绝（L3）。**有差异就进入 §5.2。**
3. 封存 T。
4. 启动 S-old（`unless-stopped`），等健康，核对它与 `sold-sealed.txt` 一致（计数、合计，以及 users、api_keys、groups、accounts 的内容指纹）。
5. 启动 N-old（`always`），等健康，核对 users / tokens / logs / top_ups 的计数、合计和指纹与基线一致（`newapi-sealed.txt`，追平后是 `newapi-caughtup.txt`）。
6. 切回 `fluxgate.pre-cutover` 和 `pool.pre-cutover`，连续 5 次探测都不是维护模式才算生效。
7. 先清除阶段标记，再把状态推进到 `old_writable`（L2）；交接记录归档，这次交接的文件移到 `archive.<id>/`。

演练 D（允许）、L1（只改用户状态也拒绝）、E（无工具时拒绝）均通过。

### §5.2 T 已有业务写入：回滚的后半段（安全 M3）

守卫发现差异后，`rollback.sh` 走下面的流程。**反向追平工具没有钉住时（生产现状，`GATE_REVERSE_TOOL` 保持阻塞），第 1 步之前就以退出码 3 拒绝**，站点保持维护、状态停在 `new_frozen`，由所有者决定向前修复 T，或等工具交付。

1. **冻结 T**：封存 T 的应用（数据库保持运行，只供工具读取），写 `t-final-watermark.txt`，并确认此后 T 不再变化。
2. **N-old 未被动过**：N-old 的应用仍是封存状态；核对它与 `newapi-sealed.txt` 一致，再写逐用户的「追平前」账 `reverse-n-before.txt`（`sql/newapi-user-ledger.sql`）。
3. **反向追平**：运行钉死路径和 sha256 的工具 `PIN_REVERSE_TOOL_PATH catch-up --state $STATE_DIR`。契约（gateway）：
   - 只读 T（只读事务），只写 N-old 的库，不碰 S-old；在一个事务里完成；幂等，被杀后重跑会收敛。
   - 按客户回放开放后的变化：余额（`quota + aff_quota = round(T 余额 × 500000)`）、状态、邮箱、在 T 上改过的密码、删除；导入 key 的状态和到期、在 T 上新建的 key；T 自己的扣费写成 N-old 的消费日志（type 2，`request_id = reverse:<T 的 request_id>`）并计入 `used_quota`；在 T 上注册的用户在 N-old 新建。
   - 有限额 key 的剩余额度（`GATE_LIMITED_KEYS`）、订阅、支付订单、充值、兑换码、邀请账本由正式工具补齐；演练替身不覆盖。
4. **逐用户对账**（`reverse-reconcile.diff` 必须为空）：用 `sql/t-user-ledger.sql` 和 `sql/newapi-user-ledger.sql` 两边各出一行一客户（键是 `md5(lower(email))`，不落个人信息），比对余额、状态（含 L1 的停用和封禁）、启用的 key 集合及到期、密码，以及「T 开放后的扣费 = N-old `used_quota` 和消费日志条数的增量」。在 T 上没改过的密码（导入占位）按 N-old 原值比对。不一致就以退出码 1 停下，状态 `new_frozen`。
5. **新基线**：写 `newapi-caughtup.txt` 和标记 `reverse.done`（两份水位的 sha256）。此后守卫以 `t-final-watermark.txt` 为基线，N-old 以 `newapi-caughtup.txt` 为基线；中途被杀后重跑 `rollback.sh` 会从这里继续，不会重复追平。然后接着做 §5.1 的第 3–7 步。

演练 E2 用 `drill/fake-reverse.sh` 替身把这条路径完整跑通（T 上 1 个客户被停用、1 个 key 改了到期、164 次扣费）；重跑 `rollback.sh` 返回 0「没有可回滚的」。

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
| `GATE_REVERSE_TOOL` | gateway | 未就绪。`rollback.sh` 的后半段已接好接口并用替身演练通过（§5.2，演练 E2）；正式工具交付并在演练 E2 上拿到证据前保持阻塞 |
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
| 0c | **（已停用：管理端改走 127.0.0.1:18092 的隧道入口，见 deploy/sub2api/OWNER-GUIDE.md A）** 经 SSH 隧道（`ssh -N -L 18090:127.0.0.1:18090 fluxgate`）登录 T 的管理端：**所有者本人**完成管理员合规确认（release 不代为确认）；在 T 上重新授权上游账号（§4.6）；不开支付、不建优惠码 | 所有者确认；T 无业务数据 |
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
- `/plaza/*`、`/brand/*`：200 或 206。`/download/*`、`/downloads/*`：404，不送出任何安装包和 `SHA256SUMS.txt`（旧下载地址关闭，`download-check.sh`，deploy/sub2api/RUNBOOK §10 第 3 步）。
- 首页不再请求 `/api/status`、`/api/user/*`。gate 和 fg-auth 要等 `GATE_WEB_AUTH` 关闭后才切到新版本（ROUTES #1）。
- 无头浏览器打开 `/`、`/models.html`、`/login`：控制台无 CSP 报错，模型数与价格接口一致。
- 访问日志里没有查询串。

## §13 安全验收清单对照

| # | 项 | 覆盖 | 证据 |
|---|---|---|---|
| 1 | 手册与演练记录 | 本文件 + REHEARSAL.md | 演练第 16 轮（T 方案，19/19） |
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
| G6 | 回滚状态机 + 反向追平 | §5，§4.7 | 演练 D、E、E2（替身）；正式工具**待 gateway** |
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
| — | 阶段 4 生产切流 | **未执行**，等待通知 | — |
