# S-old（现有 sub2api）脱敏恢复清单

- S-old 是现网 sub2api：容器 `sub2api`，库 `sub2api-postgres`，镜像 0.2.26，revision `9494105`。它是上游账号池，new-api 渠道 1 经内网 `sub2api:8080` 调用它，另有管理域名 sub2api.fluxgate.tech。
- 本清单只写表名、字段名、合成格式示例和汇总数量，**不含凭据、备份内容或真实值**。
- 行数取自 r1 备份（2026-12-21T12:23:10Z），隔离恢复后完全一致（REHEARSAL.md §1）。关联、唯一约束和字段取自现网只读的 `information_schema` 和 `pg_indexes`。

## 1. 四类数据涉及的表

**图例**：PK 主键；UK 唯一键；FK 外键（子 → 父）；「逻辑」表示没有约束、靠程序维护的关联。

### 1.1 管理身份

| 表 | 行数 | 稳定 ID / 唯一键 | 关联 | 说明（合成示例） |
|---|---|---|---|---|
| `users` | 1（role=admin，active，未开 TOTP） | PK `id`；UK `email`（`deleted_at is null` 时） | 被 `api_keys`、`auth_identities`、`usage_logs`、`user_allowed_groups`、`user_platform_quotas`、`redeem_codes.used_by` 引用 | `email=admin@example.test`，`role=admin`。`balance` 是大额占位值：Σ`balance` = 1,000,994.63092113，`frozen_balance` = 0，`total_recharged` = 0 |
| `auth_identities` | 1 | FK `user_id → users.id` | — | 登录身份（邮箱） |
| `api_keys` | 1（active，带分组；`adm_sc_` 前缀 0 个） | PK `id`；UK `key` | FK `user_id → users.id`，`group_id → groups.id` | `key=sk-<64 hex>`。**这把 key 就是 new-api 渠道 1 使用的上游 key** |
| `security_secrets` | 1（键名 `jwt_secret`） | UK `key` | 逻辑：签发和校验管理端 JWT | 存在库里，随 pg_dump 一起备份 |
| `users_pw_backup` | 1（列 `id,pw,at`） | — | 逻辑：`id` 对应 `users.id` | **不是上游表，像是人工建的密码备份表**，交 security 判断是否保留 |
| `audit_logs` | 46 | PK `id` | 逻辑：`user_id` | 管理操作审计 |

### 1.2 渠道和上游账号

| 表 | 行数 | 稳定 ID / 唯一键 | 关联 | 说明 |
|---|---|---|---|---|
| `accounts` | 1（anthropic / oauth / active / schedulable，带代理） | PK `id` | FK `proxy_id → proxies.id`，`parent_account_id → accounts.id` | `credentials` 是 jsonb，键名有 `access_token`、`refresh_token`、`expires_at`、`expires_in`、`scope`、`token_type`、`org_uuid`、`account_uuid`、`email_address`、`_token_version`。**上游 OAuth 令牌明文存在库里** |
| `proxies` | 1（socks5，active） | PK `id` | FK `backup_proxy_id → proxies.id` | `host`、`port`、`username`、`password` |
| `groups` | 2（anthropic；其中 1 个已软删） | PK `id`；UK `name`（未删时） | FK `fallback_group_id`、`fallback_group_id_on_invalid_request → groups.id` | 倍率、限额、模型路由 |
| `account_groups` | 1 | PK (`account_id`, `group_id`) | FK → `accounts`、`groups` | 账号属于哪个分组 |
| `user_allowed_groups` | 0 | (`user_id`, `group_id`) | FK → `users`、`groups` | — |
| `channels` 等 | 0 | PK `id` | — | 未使用 |
| `settings` | 44 | UK `key` | — | 站点设置：注册、支付可见性、转发 IP 头等。只记键名 |
| `redeem_codes` | 1（used） | PK `id` | FK `group_id → groups.id`，`used_by → users.id` | — |

### 1.3 历史用量

| 表 | 行数 | 稳定 ID / 唯一键 | 关联 | 汇总 |
|---|---|---|---|---|
| `usage_logs` | 485（id 1–485，2026-12-09T19:41Z 至 2026-12-21T12:17Z） | PK `id`；UK (`request_id`, `api_key_id`) | FK `user_id`、`api_key_id`、`account_id`、`group_id`、`subscription_id` | 去重后 1 个 key、1 个账号、1 个用户。Σ`total_cost` = Σ`actual_cost` = 5.369078 USD |
| `usage_billing_dedup` | 485（id 1–485） | UK (`request_id`, `api_key_id`) | 逻辑：与 `usage_logs` 一一对应 | — |
| `usage_billing_dedup_archive` | 0 | — | — | — |
| `billing_usage_entries` | 0 | PK `id` | 逻辑：`usage_log_id` | — |
| `usage_dashboard_*`、`usage_group_*` | 共 72 | — | 由 `usage_logs` 派生 | 可以重算 |

### 1.4 运维和其他

`ops_*`（共约 19.6k 行，其中 `ops_system_metrics` 19,334）、`channel_monitor_*`、`scheduler_outbox`、`schema_migrations`（305）、`atlas_schema_revisions`：都是运行状态或迁移记录，**不迁到 T**，只随备份保留。

### 1.5 恢复顺序（有外键依赖）

1. `pg_restore` 整库，自带顺序；不需要人工排序。
2. 如果按表逐个恢复或导入，顺序为：
   1. `proxies`
   2. `groups`
   3. `accounts`
   4. `account_groups`
   5. `users`
   6. `auth_identities`、`user_allowed_groups`、`user_platform_quotas`
   7. `api_keys`
   8. `redeem_codes`
   9. `usage_logs`
   10. `usage_billing_dedup`
   11. 派生表（或重算）

   `groups` 和 `proxies` 有自引用，先插入时把自引用列置空，最后回填。

## 2. 保留期和已知例外（不在库里或依赖外部密钥）

| 项 | 在哪 | 备份覆盖 | 影响 |
|---|---|---|---|
| `users.totp_secret_encrypted` | 库 | 有密文 | 解密要 `TOTP_ENCRYPTION_KEY`（`.env`）。当前 0 个用户开了 TOTP |
| 管理端 JWT 签名 | 库 `security_secrets.jwt_secret` 和 `.env` `JWT_SECRET` | 库里那份有 | 恢复到新密钥的环境后，已签发的令牌全部失效，需要重新登录 |
| 上游 OAuth 令牌 | 库 `accounts.credentials` | 有，明文 jsonb | 备份文件因此是高敏感物，必须 gpg 加密、0600。恢复出的令牌可能已被 S-old 刷新过而失效（`refresh_token` 轮换），**两边同时刷新会互相顶掉** |
| Redis（332 个键） | `sub2api-redis` | **无** | 调度状态（`sched:*`）、会话（`token_family`、`refresh_token`）、限流计数。恢复后会话失效，调度重建 |
| `/app/data/model_pricing.json`（627,518 字节）和 `model_pricing.sha256` | 容器卷 `/home/ubuntu/sub2api/data` | **无** | 价格表。T 要么用同一文件（按 sha256 核对），要么用候选镜像自带的 |
| `/app/data/config.yaml`（617 字节） | 同上 | **无** | 首次安装生成，可能含连接信息。T 用自己的 |
| `/app/data/logs/sub2api.log`（约 8.9 MB）和 docker 日志 | 同上 | **无** | 日志里有一次性管理员密码那一行（BASELINE.md §4） |
| `.env` | `/home/ubuntu/sub2api/.env`（0600） | **无** | 密钥不进备份，由所有者另行保管 |

**保留期**：r1 加密备份保留到回滚窗口结束后 30 天（建议，所有者决定，README §8）。S-old 本身在 T 开放之后的回滚窗口内保持原样，不改不删（README §10）。

## 3. pg_dump/pg_restore 能做的和需要 gateway 工具的

| 能力 | 原生 pg_dump / pg_restore | gateway 工具 |
|---|---|---|
| S-old 整库原样恢复到隔离环境或原位 | ✅ 已演练，计数完全一致 | — |
| S-old → T：管理员、上游账号、代理、分组的跨库映射（新 ID、来源前缀 `s2a-old:`） | ❌ | ✅（security G1、G3） |
| N-old → T：用户、key、余额（quota / 500000） | ❌ | ✅（G1） |
| 历史 `usage_logs` 作为记录导入 T，**不触发任何扣款** | ❌ | ✅（G2） |
| 交接后 T → N-old 的反向回放（按稳定事件 ID 去重） | ❌ | ✅（G6，`GATE_REVERSE_TOOL`） |
| 价格文件和 Redis 状态 | ❌（不在库里） | 部署脚本处理价格文件；Redis 不迁 |

## 4. 隔离恢复后的核验

**渠道可用**（不发真实上游请求）：
- `accounts`：`status=active`、`schedulable=true`、`deleted_at is null`；`credentials` 的键名齐全（只比对键名，不比对值）；`expires_at` 晚于当前时间，或者有 `refresh_token`。
- `proxies.status=active`；`account_groups` 的关联存在；分组未删。
- 要做请求级验证：只在隔离环境里**新建**一个指向模拟上游的 apikey 型测试账号（演练里用 `mock-upstream`），不使用恢复出来的 OAuth 账号，避免触发真实刷新。

**余额不变**：
- 逐户核对 `users.id → balance`、`frozen_balance`、`total_recharged`，与备份时的快照一致（`sql/sub2api-counts.sql` 只输出合计；逐户比对只在隔离环境内进行，不出报告）。
- 合计：Σ`balance` = 1,000,994.63092113，Σ`actual_cost` = 5.369078。

**用量不变**：`usage_logs` 485 行，`max(id)` 485，`usage_billing_dedup` 485 行。

## 5. 分工

- **gateway**：迁移工具（双来源、来源前缀、管理员映射）；交接状态机和入口拦截；反向回放工具；按来源的对账脚本和夹具测试。
- **release**：备份和隔离恢复（`scripts/backup-db.sh`、`scripts/restore-drill.sh`）；切换和回滚手册；演练和证据；nginx 和 deploy-check。
- **所有者**：上游凭据是否轮换（G7）；`users_pw_backup` 的处理；备份保留期。
