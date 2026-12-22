# 反向追平工具的源端读取契约（release → gateway）

这份契约是 release 对 gateway 反向追平工具（`GATE_REVERSE_TOOL`）的要求，用于回滚后半段（README §5.2）：T 开放后有业务写入时，由工具把 T 的变化写回 N-old，再由 rollback.sh 独立逐户对账。
- 文中只有表名、视图、列名、角色名和环境变量名，**没有任何值**。
- 视图和角色只在隔离演练里创建。生产库建视图和角色要等所有者批准（README §9 第 18 项）。
- 视图定义：
  - T 侧：[sql/reverse-source-t.sql](sql/reverse-source-t.sql)
  - N-old 侧：[sql/reverse-source-nold.sql](sql/reverse-source-nold.sql)
- 两份都在隔离演练库上执行通过，记录在 REHEARSAL.md §2。

## 1. 只读源

| 一侧 | 库 | 工具读的对象（schema `cutover_ro`） | 角色 | 权限 |
|---|---|---|---|---|
| T（读） | T 的 sub2api 库 | `t_users`、`t_keys`、`t_usage`、`t_user_subscriptions`、`t_user_allowed_groups`、`t_user_platform_quotas` | `cutover_reverse_ro` | 只有 `cutover_ro` 的 USAGE 和视图的 SELECT；public 下的表全部收回；角色默认 `default_transaction_read_only=on`。演练实测：读 `public.users` 被拒；`SET default_transaction_read_only=off` 后再 `BEGIN READ WRITE` 写 public 表，仍然报 permission denied |
| N-old（读） | N-old 的 new-api 库 | `n_users`、`n_tokens`、`n_reverse_logs` | `cutover_reverse_ro` | 同上，只读视图 |
| N-old（写） | 同上 | public 的 `users`、`tokens`、`logs`；`cutover_ro.reverse_scope`（只读）；函数 `cutover_ro.register_t_user()` | `cutover_reverse_writer` | 列级授权（`sql/reverse-source-nold.sql` 文件头）：`users` 只有 SELECT 和 UPDATE，**没有 INSERT**；`tokens` 和 `logs` 有 SELECT、INSERT，`tokens` 还有 UPDATE；`tokens`、`logs` 序列的 USAGE。行级安全：只看得到、写得到本次交接范围里的客户（QA H1，见 §2）。没有 DELETE，也不能读写其他表（实测读 `top_ups` 被拒） |

- 工具**自己**通过这两个角色读取两侧，不再由 release 交给它 JSON（源端独立读取）。
- 工具不连接 S-old，也不写 T。
- 导入工具读取 N-old 时，可以复用 `cutover_reverse_ro` 的同类角色（L11）。

视图要点（完整定义见 SQL 文件）：

| 视图 | 列 |
|---|---|
| `t_users` | `t_user_id`、`n_user_id`、`user_ref`、`role`、`email`、`username`、`enabled`、`deleted`、`balance_units`、`password_hash_if_changed`、`concurrency`、`rpm_limit` |
| `t_keys` | `t_key_id`、`t_user_id`、`n_token_id`、`key_value`、`key_format`（`sk` 或 `custom`）、`enabled`、`deleted`、`expires_epoch`、`quota_mode`、`remain_units`、`group_name`、`ip_allow`、`ip_block`、`rate_limit_5h`、`rate_limit_1d`、`rate_limit_7d` |
| `t_usage` | `request_id`、`t_user_id`、`t_key_id`、`model`、`input_tokens`、`output_tokens`、`cost_units`、`stream`、`created_epoch`（只含 T 自己的请求，不含 `s2a-old:` 历史） |
| `t_user_subscriptions` | `t_user_id`、`group_name`、`status`、`starts_epoch`、`expires_epoch`、`deleted` |
| `t_user_allowed_groups` | `t_user_id`、`group_name` |
| `t_user_platform_quotas` | `t_user_id`、`platform`、`daily_limit_usd`、`weekly_limit_usd`、`monthly_limit_usd` |
| `n_users` | `n_user_id`、`user_ref`、`role`、`email`、`username`、`enabled`、`deleted`、`balance_units`、`quota`、`aff_quota`、`used_quota`、`user_group` |
| `n_tokens` | `n_token_id`、`n_user_id`、`key_value`、`enabled`、`deleted`、`status`、`expires_epoch`、`quota_mode`、`remain_units`、`group_name`（为空时取用户的分组）、`token_group`、`ip_allow`、`model_limits_enabled`、`model_limits` |
| `n_reverse_logs` | `request_id`、`n_user_id`、`n_token_id`、`cost_units`、`created_epoch`（只含 `reverse:` 前缀的消费日志） |

## 2. 稳定关联

| 对象 | 关联键 | 来源 |
|---|---|---|
| 用户 | `user_ref` | **只按 id 关联（QA H2）**，不看用户名，也不看 `users.notes`。导入的客户：`n:<N-old users.id>`，T 侧只查导入回执 `cutover_import_receipts`（`source_instance='new-api'`、`entity_type='user'`、`target_id`）。T 上新注册的客户：`t:<T users.id>`，在 N-old 只能通过 `cutover_ro.register_t_user()` 建，这个函数把（交接 id、T id、N-old id）记进 `cutover_ro.reverse_registered`；N-old 侧的 `user_ref` 由这张登记表还原（只认当前交接 id 的行）。**不用 e-mail 作关联键**：e-mail 可能为空（gateway 迁移 253 允许空 e-mail），在 T 上也可能被改 |
| 追平范围 | `cutover_ro.reverse_scope` | `rollback.sh` 在调用工具之前，以 N-old 所有者身份按回执写入（`lib.sh` 的 `reverse_scope_write`）：每个 role=user 的 T 用户一行（交接 id、T id、N-old id，N-old id 为空表示在 T 上注册）。缺失、重复或冲突的映射让整批拒绝（退出码 3），范围为空。回执指向 N-old 管理员或 root 的 T 用户不进范围。工具必须按这张表找 N-old 用户，范围外的 T 用户一个都不能碰（输出 `reverse_out_of_scope=N`）。writer 的行级安全也以它为准 |
| key | key 的规范值 `key_value` | 规范值是 T 上的 key 去掉开头的 `sk-`，非 `sk-` 格式的自定义 key 原样保留（`key_format=custom`）。N-old 的 `tokens.key` 本来就不带 `sk-`，所以两侧规范值相同。导入的 key 另有 `n_token_id`，只查回执：`entity_type = 'key'`，`source_id` 是 N-old 的 `tokens.id`，`target_id` 是 T 的 `api_keys.id`（QA L4，已和 gateway 对齐）。更新导入的 key 时，N-old token 的 `user_id` 必须等于该客户映射到的 N-old 用户。T 上新建的 key 按规范值在 N-old 插入一次；`tokens.key` 有唯一约束，这一点就是幂等键 |
| 回执的取值 | `cutover_import_receipts` | **`source_instance = 'new-api'`**（gateway 已确定，用户和 key 回执都用这个值）；`entity_type` 只有 `user` 和 `key`。release 读回执时：同一来源下出现其他 `entity_type`、一个 T 用户或 T key 有多条回执（目标重复）、两个 T key 指向同一个 N-old token（`token_mapped_twice`，安全 H2b；回执主键现在已排除这种情况，253 改主键时仍然有效，演练 MAP 临时去掉主键验证）、开放前就存在的 T key 没有回执、key 回执指向不存在的 token 或别人的 token，都拒绝整批（退出码 3，演练 MAP）。目标唯一性在读的时候检查；目标唯一约束、旧别名检查和重复预检由 gateway 的 253 迁移负责，release 不建唯一索引，253 加了 `(source_instance, entity_type, target_id)` 唯一索引时 release 也不会建冲突的索引。读取值放在一处：`coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api')`，默认就是 `new-api` |
| 分组 | 分组名 | T 的 `groups.name` 等于 N-old 的分组字符串。N-old token 的分组为空时，取该用户的 `users.group` |
| 订阅 | 无映射 | T 的订阅按分组和时间窗计（`user_subscriptions.group_id`），N-old 的订阅按套餐和额度计（`user_subscriptions.plan_id`、`amount_total`），两边结构不同，也没有批准的换算。在 gateway 给出映射并经所有者批准以前，按第 3 节「只在一侧存在」处理 |
| T 的请求 | `reverse:<T usage_logs.request_id>` | 写入 N-old `logs.request_id`，每个 T 请求只写一次 |
| 导入时写进 T 的来源 | — | 关联只看回执表（导入替身和 gateway 导入工具都写）。替身另外写 `users.notes = 'new-api:<id>'`、`api_keys.name = 'new-api:<id> <原名>'`，只给演练脚本查数用，追平和对账都不读。S-old 历史用量：`request_id = 's2a-old:<id>'`。导入后没改过的密码：`password_hash` 以 `!imported` 开头（替身），或等于 `cutover-login-disabled`（gateway 导入工具） |

## 3. N3 字段：两侧列名与换算

单位：N-old 的额度是整数，500000 = $1；T 的金额是美元小数。换算统一用 `round(美元 * 500000)`。

| 字段（覆盖声明名） | T 侧 | N-old 侧 | 怎么核对 |
|---|---|---|---|
| `user_balance` | `round(users.balance * 500000)` | `users.quota + users.aff_quota` | 两侧逐户相等 |
| `user_status` | `status='active'` 为启用，其余都算停用 | `status=1` 为启用，其余都算停用 | 两侧逐户相等 |
| `user_password` | `password_hash`，在 T 上改过时才有值 | `users.password`（bcrypt） | T 上改过就相等；没改过时 N-old 保持原值 |
| `user_email` | `email` | `email`（导入时由用户名生成的 `@import.invalid` 地址不写回） | 工具负责写回 |
| `user_deletion` | `deleted_at` | `deleted_at` | 被删除的客户不出现在逐户账本里 |
| `user_registration` | 开放后注册、没有回执的 role=user 客户（开放前就有却没有回执的，整批拒绝） | `register_t_user()` 建的用户，用户名 `t2a-<T id>`，被占用时 `t2a-<T id>-<6 位十六进制>`；映射看登记表 | 两侧都出现在逐户账本里 |
| `usage_charges` | `t_usage.cost_units`，按用户求和、计行数 | `logs`（`type=2`，`request_id='reverse:<…>'`，`quota=cost_units`）；`users.used_quota` 和 `tokens.used_quota` 增加同样的数 | 每户的扣费和行数等于 N-old 自封存以来的变化 |
| `key_value` | `key_value`（含 `custom`） | `tokens.key` | 每户启用中的 key 集合相同 |
| `key_revocation` | `enabled=false`（停用或删除） | `status<>1` 或 `deleted_at` 非空 | 同上：被吊销的 key 在 N-old 也必须离开启用集合 |
| `key_expiry` | `expires_at`；空值表示永不过期，记作 -1 | `expired_time`；-1 表示永不过期，其余是 Unix 秒。**0 不是「永不过期」**，而是 1970-01-01，即已过期，工具不得把空值写成 0 | 每把启用 key 的值相等 |
| `key_quota` | `quota=0` 表示不限额；否则剩余额度 = `round((quota - quota_used) * 500000)`，最小 0 | `unlimited_quota=true`；否则看 `remain_quota` | 不限额对不限额；限额时剩余额度相等。收紧（T 上调低）必须写回 |
| `key_group` | `group_name` | `group_name`（token 的分组为空时取用户的分组） | 相等 |
| `key_ip_allowlist` | `ip_whitelist`（JSON 数组），排序后用逗号连接 | `allow_ips`（按换行分隔）；去掉空格和逗号，排序后用逗号连接 | 相等 |
| `key_limits_t_only` | `ip_blacklist`、`rate_limit_5h`、`rate_limit_1d`、`rate_limit_7d` | 无 | **只在 T 侧存在**：必须和开放时一样（新建的 key 必须是 0 和空）。T 上改过就拒绝回滚 |
| `key_model_limits` | 无（T 按分组限模型） | `model_limits_enabled`、`model_limits` | **只在 N-old 侧存在**：工具不得修改，追平前后逐把相等；工具新建的 key 不带模型限制 |
| `user_group` | 只有专属分组授权 `user_allowed_groups`，用户本身没有分组 | `users.group` | 两侧无映射：T 的授权必须和开放时一样，N-old 的 `users.group` 不得被工具修改 |
| `user_concurrency` | `users.concurrency` | 无 | 只在 T 侧存在：和开放时一样。T 上新注册的客户必须等于 T 设置 `default_concurrency`（没有设置时为 5） |
| `user_rpm` | `users.rpm_limit`（0 表示不限） | 无 | 同上，新注册的客户等于 `default_user_rpm_limit`（没有设置时为 0） |
| `user_subscriptions` | `t_user_subscriptions` | `user_subscriptions`（套餐制） | 两侧无映射：T 必须和开放时一样（新注册的客户没有订阅），N-old 不得被工具修改 |
| `user_platform_quotas` | `t_user_platform_quotas` | 无 | 只在 T 侧存在：和开放时一样 |
| `source_reader` | — | — | 工具自己通过第 1 节的角色和视图读取两侧，不依赖 release 交给它的文件 |

- 「只在一侧存在」的字段，工具同样要声明覆盖。声明的意思是：工具会检查这些字段，T 侧有变化时以退出码 3 拒绝；N-old 侧的这些字段不写。
- rollback.sh 也会独立核对这些字段，用的是开放时的逐户快照 `t-open-fixed.txt` 和追平前后的 N-old 快照。

## 4. rollback.sh 的调用约定

调用顺序（`rollback.sh` 的 `reverse_catchup`，状态 `new_frozen`，T 和 N-old 的应用都已停止）：

1. **覆盖声明**：`"$PIN_REVERSE_TOOL_PATH" capabilities`
   - 输出每行一个 `covers=<字段名>`，字段名取第 3 节第一列，共 21 个。
   - 退出码 0。
   - 少声明任何一个字段、命令不存在，或退出码不是 0，rollback.sh 都会拒绝（退出码 3），在日志里列出缺了哪些字段，状态保持 `new_frozen`，N-old 不开放写入。
2. **追平**：`"$PIN_REVERSE_TOOL_PATH" catch-up --state "$STATE_DIR"`，带下面的环境变量。
3. rollback.sh 独立做逐户对账（第 3 节），对账通过后才继续回滚。

传给工具的环境变量（只有变量名，值不进仓库，也不进日志）：

| 变量 | 内容 |
|---|---|
| `REVERSE_T_DSN` | T 的连接串，角色 `cutover_reverse_ro` |
| `REVERSE_NOLD_DSN` | N-old 的连接串，角色 `cutover_reverse_writer` |
| `REVERSE_HANDOVER_ID` | `handover.record` 里的 `handover_id` |
| `REVERSE_SOURCE_INSTANCE` | 固定为 `fluxgate-sub2api-t`（gateway 表里的 `source_instance`） |
| `REVERSE_STATE_DIR` | 状态目录（只读使用） |
| `REVERSE_OUT_DIR` | 工具的输出目录 `$STATE_DIR/reverse/`，权限 0700；写预映像和摘要 |
| `REVERSE_OPEN_AT` | T 开放时刻（UTC，ISO 8601） |
| `REVERSE_T_OPEN_WATERMARK` | `t-open-watermark.txt` 的路径 |
| `REVERSE_T_FINAL_WATERMARK` | `t-final-watermark.txt` 的路径（T 封存后的水位） |
| `REVERSE_T_OPEN_FIXED` | `t-open-fixed.txt` 的路径（开放时只在 T 侧存在的字段的逐户快照，§3） |
| `REVERSE_NOLD_SEALED_WATERMARK` | `newapi-sealed.txt` 的路径 |

- 两个连接串放在 `PIN_REVERSE_ENV_FILE` 指向的文件里，权限 0600。rollback.sh 只把它导入工具进程的环境，不打印。
- 演练替身另外使用 `DOCKER`、`NEWAPI_PG`、`T_PG`（经 `docker exec` 连接），这些变量只在演练里用。

退出码：

| 码 | 含义 | rollback.sh 的处理 |
|---|---|---|
| 0 | 全部写入，工具自己的核对没有差异。重跑时没有任何变化，也返回 0，并输出 `changed=0` | 继续做独立逐户对账 |
| 1 | 出错，事务已回滚，什么都没写 | 退出码 1，状态保持 `new_frozen` |
| 2 | 参数错误 | 退出码 1，状态保持 `new_frozen` |
| 3 | 拒绝：遇到不支持的映射，或者 T 上改了只在 T 侧存在的字段；什么都没写 | 退出码 3（拒绝），状态保持 `new_frozen` |
| 4 | 写入后工具自己核对出差异，事务已回滚 | 退出码 1，状态保持 `new_frozen` |

输出格式：只有标识符，没有 key、密码、e-mail 或金额明细。`rollback.sh` 只把下面这几种行落盘（白名单），其余输出只经过内存里的分类器，不写到任何文件（QA M1、N2，coco/gateway (a)）；DSN 在调用工具之前先校验格式，不符合就拒绝（`dsn_invalid`），工具不会被调用：`reverse_*=<整数>`、`account=<n:|t:id> field=<字段> reason=<原因>`、`reconcile_differences=<整数>`。失败时 rollback.sh 自己只记一个固定分类（`dsn_invalid`、`auth_failed`、`connect_failed`、`permission_denied`、`interface_mismatch`、`not_frozen`、`reconcile_difference`、`verifier_failed`、`tool_failed`、`refused`）。
- stdout 和 `$REVERSE_OUT_DIR/summary.env` 每行一个 `键=值`：
  - `handover_id=`、`reverse_users=`、`reverse_keys=`、`reverse_charges=`、`changed=`
  - 每个声明覆盖的字段一行 `covers=<名>`
- 拒绝或出现差异时，每条输出 `account=<user_ref> field=<字段名> reason=<短语>`。

幂等：
- 写 N-old 全程只用**一个事务**。
- 第一次运行先把每户追平前的 `used_quota` 和 `quota` 写进 `$REVERSE_OUT_DIR/pre-image.tsv`（先写临时文件再改名），以后每次重跑都用这份预映像，按绝对值写入。
- 插入的幂等键：
  - 用户：登记表 `reverse_registered` 的（交接 id、T id），由 `register_t_user()` 保证，重跑返回同一个 N-old id
  - key：规范值
  - 消费日志：`reverse:<T request_id>`
- 中途被杀以后重跑，结果和只跑一次相同。
- rollback.sh 在第一次追平之前保存 N-old 的逐户账本（`reverse-n-before.txt`），重跑时沿用。

## 5. 与 gateway 现有候选的对照（截至 7fd8690）

### 5.1 早期候选（c306a8d、436ce7c、bcb09c0）

- 命令是 `cutover-replay <reverse-replay|reconcile> <restricted.json>`，只用 `CUTOVER_TARGET_DSN`，只读写自己的 `cutover_*` 表。
- 不读 T，也不写 N-old 的 `users`、`tokens`、`logs`。没有 `capabilities`，没有 `catch-up --state`。
- N3-RELEASE.md 写的输入字段名是 snake_case，但 Go 结构体没有 json 标签。照文档的写法运行，bcb09c0 返回「lacks stable source identity」。

### 5.2 7fd8690：已作为独立核对器接入

- 命令是 `cutover-replay reconcile <source-instance>`，环境变量是 `CUTOVER_SOURCE_DSN`（T）和 `CUTOVER_TARGET_DSN`（N-old）。
- 两边都读 `cutover_n3_keys` 和 `cutover_n3_users`；目标侧还要读 `cutover_writer_handoff`，要求状态 frozen 且尚未 handed_off。
- 比对内容：
  - key：缺失；目标额度大于来源时报 `permission_expanded`；分组、吊销、到期、模型、凭据类型逐项比对。
  - 用户：缺失；分组和订阅逐项比对；并发和 RPM 是目标大于来源时报 `permission_expanded`。
- 退出码：有差异或出错退出 1，同时逐条输出 `account=… field=… reason=…`；用法错误退出 2；通过时退出 0 并输出 `reconcile_differences=0`。CI 全绿。
- **共用接口文件** `sql/cutover-n3-interface.sql`，版本标记 `fluxgate-n3/1`（视图 `cutover_ro.cutover_n3_interface`，以及视图注释）。
  - 两个库上原样执行同一个文件。release 和 gateway（PR 35）都按提交号和 sha256 钉住它。
  - 文件头写明了四个视图的列、类型、含义和授权：`cutover_n3_keys`、`cutover_n3_users`、`cutover_writer_handoff`、`cutover_n3_interface`。改动任何一项都要换版本号，两边重新钉住。
  - 视图读的是各库 side 文件里定义的暂存视图 `cutover_ro.n3_keys_src`、`cutover_ro.n3_users_src`：T 上来自 `sql/reverse-source-t.sql`，N-old 上来自 `sql/reverse-source-nold.sql`。
  - 账号键是 §2 的 `user_ref`；key 引用是去掉 `sk-` 的 key 值的 md5，不出现 key 本身。
  - 额度换算成 N-old 单位，无限额度记为 bigint 最大值；到期是 epoch 秒的文本形式，`-1` 表示永不过期。
  - 模型、凭据类型、用户分组、并发、RPM、订阅两边都填固定的 `-` 或 0：这些字段由发布侧的 `t-user-fixed` 和 `n-fixed` 两项检查负责。
  - `cutover_writer_handoff` 读 `cutover_ro.handover_state`。release 在每次状态变化时都写上**当前**交接 id（`lib.sh` 的 `nold_writer_state`）：drain 写 `old_frozen`，open 写 `new_writable`，追平前写 `new_frozen`，归档时写 `archived`。`frozen` 只在 `new_frozen` 时为真，所以结束或归档的交接不会被当作冻结证明（QA M4，coco/gateway (b)）。`handed_off` 恒为 false，release 不让工具完成交接。所以 `PrepareReverseReplay` 和 `CompleteWriterHandoff` 都用不上。
  - 追平会话（QA N1）：N-old 上 `cutover_ro.handover_state` 是视图，记录在 `handover_state_rec`。只有发布侧的追平会话（N-old 所有者或超级用户的会话拿着 advisory lock `(8095, 1)`，`cutover_ro.catchup_active()`）活着时才显示 `new_frozen`，否则显示 `new_frozen_inactive`。所以 `frozen` 和 writer 的范围只在 `rollback.sh` 调用工具和核对器的那段时间为真；单独运行核对器（不经过 `rollback.sh`）会看到 `frozen = false`。接口文件和列都没有改。N-old 重新开放前，release 写 `released`。
  - 授权：只有 `cutover_reverse_ro` 能读这四个视图，默认只读，`search_path` 只有 `cutover_ro`。它读不到 public、`t_*`、`n_*`，也读不到 `handover_state` 本身；PUBLIC 继承来的权限已收回（`sql/reverse-privileges-check.sql`，演练 PRIV）。
- 7fd8690 自带的 `cutover_n3_*` 表和 `reverse-replay` 写入路径，在这里不用：release 只把它当只读核对器。
- `rollback.sh` 的调用方式：从 T_PG 的镜像起一个一次性容器，挂上 T 和 N-old 两个网络，以只读方式挂载钉死的二进制。DSN 从 `PIN_REVERSE_ENV_FILE`（0600）按变量名传入，不出现在命令行和日志里。
- 钉死项：`PIN_REVERSE_VERIFIER_PATH`、`PIN_REVERSE_VERIFIER_SHA256`、`PIN_REVERSE_ENV_FILE`（PINS.env.example）。
- 演练证据，见 REHEARSAL.md：
  - E2a：漏掉额度时，核对器退出 1，报 `permission_expanded`。
  - E2b：DSN 错误或没有 SELECT 权限时，核对器退出 1。
  - E2：连续两次退出 0，两次输出相同。
  - E2q：QA 指出的漏报（目标偏低、缺失、多余）都由发布侧对账拦住，核对器的结果只记录。
  - E2c：6 种畸形 DSN 下，`rollback.sh` 只记分类，落盘文件和证据里都没有密码，原始输出的临时文件已删除。
- 解析方式：`rollback.sh` 看退出码。非零就停下，退出码 6。原始输出只进 0600 临时文件；落盘的只有白名单行和一个固定分类（第 4 节），分类只写日志，不参与判断。

### 5.3 仍缺

7fd8690 不写 N-old，所以不是追平工具。把它钉成 `PIN_REVERSE_TOOL_PATH` 时，覆盖闸门会以退出码 3 拒绝，因为它没有 `capabilities`（演练 E2r）。正式的 `catch-up --state` 还要满足：
- §3 的 21 个字段全部声明并带回；
- §4 的环境变量和退出码；
- 只写 N-old 的 `users`、`tokens`、`logs`，在一个事务里完成，并且幂等；
- 映射只按 `cutover_ro.reverse_scope` 和 `REVERSE_HANDOVER_ID`，新客户只通过 `register_t_user()` 建（writer 没有 `users` 的 INSERT）；
- 不出现 `SET … read_only` 或 `BEGIN READ WRITE`；读 T 只用 `cutover_reverse_ro`。

## 6. 正向导入的登录资格接口 fluxgate-authstate/1（release → gateway 导入工具）

这一节约束正向导入（N-old → T），不是反向追平。接口文件是 `sql/source-auth-state-nold.sql`，在 N-old 上由库所有者执行。两边都按提交和 sha256 钉住它；列、类型、授权或含义有任何改动，都要换新的版本字符串，两边重新钉。

- **两个来源值不同（gateway 已确定）**：登录资格视图的 `source_instance` 是 `fluxgate-newapi-n-old`；导入回执 `cutover_import_receipts` 的 `source_instance` 是 `new-api`（§2）。两者不能互换。
- **版本和来源**：导入工具在写 T 之前先读 `cutover_source_auth_interface (version text, source_instance text)`。必须恰好一行，`version` 等于钉住的 `fluxgate-authstate/1`，`source_instance` 等于本次导入的来源 `fluxgate-newapi-n-old`。缺视图、多行、版本不符、来源不符，都以非零退出码拒绝，T 上不留任何写入。视图的 comment 也是版本字符串，供人工核对。
- **读法**：`SELECT password_eligible, totp_enabled, oauth_only FROM cutover_source_auth_state WHERE source_instance = $1 AND user_id = $2`。每个导入用户必须恰好一行。缺行、重复行、缺列，或者三列中有任何一列是 NULL，都要拦下整批导入。
- **含义**（列定义见文件头）：不能确定的值一律是 NULL，绝不是 false。账号停用或已软删时，`oauth_only` 和 `oauth_login_available` 都是 false；账号状态读不到时，两列都是 NULL（安全 V1）。`two_fas.is_enabled` 为 NULL 时，`totp_enabled` 和 `totp_locked` 都是 NULL（V3）。`users.password` 为 NULL 时，`has_password`、`password_eligible` 和 `oauth_only` 都是 NULL（V4；N-old 这一列本是 NOT NULL，这条是防御）。
- **只读状态**：视图不含密码 hash、TOTP 密钥、备用码、passkey 公钥或凭据 id、第三方 subject。登录资格只通过视图读取，导入角色不需要 `users.password`。演练里的 `cutover_import_ro` 读不到 `users.password`、`users.access_token`、`two_fas`、`two_fa_backup_codes` 和 `passkey_credentials`（演练 AV）。生产上怎么授权由所有者决定。
- **验证**：`drill/source-auth-state-test.sh` 在 CI（repo checks）和本地都会跑，在一次性的无网络库上逐值断言。演练 AV 用替身导入证明：版本不符时，导入以非零退出拒绝，T 上没有新用户。
