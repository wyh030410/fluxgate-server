# 演练记录

所有演练都在本地 F: 盘上进行，**没有在生产主机上做过**：
- WSL2 发行版 `fg-cutover95`，磁盘在 `F:\fluxgate-build-tmp\cutover-95\wsl\`
- N-old 和 S-old 在 compose 项目 `fgcut95`（端口 14210–14218，只绑 127.0.0.1）；T 用仓库里的 [`target/docker-compose.yml`](target/docker-compose.yml) 原样起（项目 `fluxgate-sub2api-t`，127.0.0.1:18090），只叠加 `drill/t-override.yml` 挂演练 CA
- 只有合成数据（`*@canary.test`、`CANARY` 凭据）
- 密钥每次运行时生成，存在发行版内的 `/root/drill/{.env,sold.env,t.env}`（0600），不入库；T 的密钥与 S-old 的互不相同

镜像与现网一致：
- S-old 用现网 digest `2fae951d…`（0.2.26）。演练里的 T 也用这个 digest，只为验证流程，**不代表候选**（候选 digest 待 gateway，BASELINE.md §5）
- N-old 用现网二进制（sha256 `1f63760f…`），放在上游基础镜像上
- 上游模型是 nginx mock：HTTPS（演练 CA 签发，因为 URL allowlist 开启后 sub2api 只接受 https 上游），每次调用固定返回 1000 输入 + 500 输出 token

拓扑与生产相同：N-old 的 channel 1 是 anthropic 类型，用 S-old 的 key 经 S-old 调上游。所以 N-old 的每次调用同时在 N-old `logs` 和 S-old `usage_logs` 各留一行。

脚本与生产用的是**同一份** `scripts/*.sh`，只通过 `drill/drill.env` 覆盖容器名、端口和 nginx 路径。演练里替代 gateway 交付物的只有两个：
- `drill/fake-import.sh`：导入替身，实现 README §4.2 的导入契约
- `drill/backup-drill.sh`：只算 dump 的 hash 后丢弃，不落盘

演练用的 `PINS` 由 `run-drill.sh` 生成，闸门**只在演练里**标为 closed，以便走完流程；生产闸门仍全部 open。

## 1. 备份与隔离恢复演练（真实生产数据，2026-12-21）

| 项 | new-api（N-old） | sub2api（S-old） |
|---|---|---|
| 备份时间（UTC） | 2026-12-21T12:23:09Z | 2026-12-21T12:23:10Z |
| 方式 | `pg_dump -Fc --serializable-deferrable`，容器内 `ionice -c3 nice -n19`，经管道交给 gpg 加密（公钥指纹 `0E46CFC9…FD397E`），明文从不落盘 | 同左 |
| 文件 | `newapi-20261221T122309Z.dump.gpg`，123,009 字节 | `sub2api-20261221T122310Z.dump.gpg`，375,668 字节 |
| 密文 sha256 | `8136243f…` | `03d94d04…` |
| 明文 sha256 | `d67540fd…` | `d00ec06c…` |
| 一致性（dump 前后业务计数相同） | yes | yes |

- 位置：`/home/ubuntu/backups/pre-sub2api-r1.J1epCdVp/`，目录 0700，文件 0600，在 web 目录和 compose 目录之外。目录内有 MANIFEST，记录时间、大小、两种 hash 和指纹。
- 私钥不在服务器上，也不和备份放在同一台机器上。它在 `F:\fluxgate-build-tmp\cutover-95\restricted\gnupg`（ACL 仅当前用户）。最终保管人和位置由所有者决定（README §9-3）。
- 恢复演练（`scripts/restore-drill.sh`）：
  - 解密经管道直接交给一次性 postgres 的 `pg_restore`，**不生成明文 dump 文件**。容器在 `--internal` 网络上（无出网），不开端口。
  - `pg_restore --exit-on-error --no-owner` 两库都成功；解密后的明文 sha256 与 MANIFEST 一致。
  - `sql/*-counts.sql` 的全部表计数和业务指标与备份时**完全相同**：
    - N-old：29 用户，36 key（18 有效、18 软删），`logs.max_id` 500，0 条充值
    - S-old：1 用户，1 key，`usage_logs.max_id` 485，485 条去重记录
  - 演练容器和卷在 2026-12-21T12:28:49Z 销毁。
- S-old 的完整恢复清单（表、外键、顺序、例外项、核对方法）见 [RESTORE-S-OLD.md](RESTORE-S-OLD.md)。

## 2. 交接与回滚演练（T 方案）

### 2.0 第 28 轮（40/40 通过，PR #45 第四轮：L4、安全第 12 节、QA N1–N6）

- 运行：2026-12-22T01:19:37–01:43:05Z，用的是提交时的候选文件（`artifacts.sha256` 34 项）。替身和核对器同第 24 轮（导入替身、追平替身、gateway `7fd8690` 只作核对器）。用 gateway 真实追平工具做的回滚**仍未演练**，要等 gateway 给出能编译的 PR 35 SHA 再配对。
- 证据：[`drill/evidence/run28-*`](drill/evidence/)（76 个文件，已脱敏；结果行 `run28-results.txt` 40 行）。导出时做了两项检查：
  - 主机扫描：命中 0 个文件，没有演练 IP，也没有本机路径。
  - 密钥扫描：命中 8 个文件，内容只有「键名 + 长度」、列名和 URL 金丝雀（这个测试本来就是要验证 URL 里带 key 会被拒）。没有 DSN 用户信息、`password=` 的值或演练密码金丝雀。
- 演练数据在 2026-12-22T01:44:12Z 销毁：两个 compose 项目 `down -v`（10 个容器、5 个卷），没有残留网络，状态目录、证据原件、演练密钥和 DSN 文件也一并删除。
- 之前几轮的结果（日志在 `F:\fluxgate-build-tmp\cutover-95\reports\run2{5,6,7}-drill.log`，不入库）：
  - 第 25 轮只验 L4，全部通过。
  - 第 26 轮验 L4 加安全第 12 节，39/39。
  - 第 27 轮加上 QA N1–N5，39/40。失败的只有 RO 的 N4 断言：导入角色会话默认只读，建临时表先被只读挡住，测到的不是权限。改为先 `set default_transaction_read_only = off` 再建临时表；同一轮里 PRIV 已经从目录断言 TEMPORARY 为假。

这一轮新增或改了断言的实验（其余实验断言不变，结果见 `run28-results.txt`）：

| 实验 | 验证什么 | 第 28 轮结果 |
|---|---|---|
| N1 | QA N1 / coco：追平中途 `kill -9` 之后，只看数据库就能确认没有可写范围、没有 `frozen=true` | PASS。追平中：writer 看到 4 个 N-old 用户，`cutover.sh writer-check` 退出 1（`catchup_session=true\|frozen=true\|writer_can_write=true`）。kill 进程组后：<br>• 会话 0 秒内消失。<br>• writer-check 退出 0（`effective=new_frozen_inactive\|frozen=false\|scope_rows=4\|writer_can_write=false`）。<br>• writer 看到 0 行，改已映射用户是 UPDATE 0。<br>• 含 DSN 密码的文件 0 个，原始输出目录 0 个，残留替身进程 0 个。<br>4 行范围记录要等下一次回滚开始或 preflight 才清掉，但没有追平会话时它们不生效 |
| WR | QA H1 / N1、安全 H1b：没有追平会话时 writer 什么都不能写；INHERIT 成员拿不到 writer 权限 | PASS。没有会话：状态 `new_frozen_inactive`，writer 看到 0 行，UPDATE 0。有会话：`new_frozen:true:true`，范围 4 个用户；root、管理员和范围外客户都是 UPDATE 0；给 root 插 key 被行级安全拒绝。临时成员角色（INHERIT writer）是 UPDATE 0，权限核对标出 HAS_MEMBERS，随后删除该角色 |
| MAP | QA H2、安全 H2b：key 回执（同一 N-old token 映射两次） | PASS。按用户的重复回执是 `receipts>1`；key 回执的几种情况都退出 3，范围 0 行，writer 0 行：<br>• 重复：`key_receipts>1`<br>• 跨账号：`key_owner`<br>• 缺失：`key_no_receipt`<br>• 同一 N-old token 被映射两次：`nt:1\|token_mapped_twice`<br>• 其他类型：`receipt_type`<br>回执和主键都已恢复 |
| E2c | QA M1 / N2：6 种畸形 DSN | PASS。6 种都在调用任何工具之前被拒：`rollback.sh` 退出 3，分类 `dsn_invalid`，没有启动工具，也没有建会话。`STATE_DIR`（含 `release.log`）、证据和 TMPDIR 里含密码的文件都是 0，没有原始输出目录。核对器的原始输出只经管道进分类器，不落盘 |
| PRIV | 三边的权限目录断言；QA N5 | PASS：T 0/35、N-old 0/142、S-old 0/7 不符。NOLOGIN 组 `fg_group_extra` 和非托管的 `cutover_gw_extra` 都保留了 TEMPORARY，apply 输出列出了它们 |
| RO | QA N4：导入角色没有 TEMP | PASS：关掉会话只读之后，`cutover_import_ro` 建临时表报 `permission denied to create temporary tables` |
| AV | 安全 M2b：导入角色只能读白名单列 | PASS：`users.password`、`access_token`、`setting`、`github_id` 和 `two_fas.secret` 都被拒，登录资格视图能读（4 行） |
| E2 | 正常回放 | PASS：核对器两次退出 0，`reconcile_differences=0`，幂等；4 个客户对账为空；174 笔扣费 = 174 条 `reverse:` 日志。归档后写入状态 `archived`，writer 看到 0 行 |

### 2.0a 第 24 轮（39/39 通过，PR #45 第三轮修复）

- 运行：2026-12-21T22:58–23:20Z，`bash drill/run-drill.sh <repo>`，用的是提交时的候选文件（`artifacts.sha256` 34 项）。替身和核对器同第 19 轮（导入替身、追平替身、gateway `7fd8690` 只作核对器）。用 gateway 真实追平工具做的回滚**仍未演练**：PR 35 `cbe5119` 编译不过，等 gateway 给能编译的 SHA 再配对。
- 证据：[`drill/evidence/run24-*`](drill/evidence/)（70 个文件，已脱敏；结果行 `run24-results.txt` 39 行）。导出时检查过：没有 DSN 用户信息、没有 `password=` 的值、没有演练密码金丝雀；命中 `secret|password` 的只有「键名 + 长度」、列名和结果说明。
- 演练数据在 2026-12-21T23:21:12Z 销毁：两个 compose 项目 `down -v`（10 个容器、5 个卷），没有残留网络；状态目录、证据原件、演练密钥、DSN 文件、7fd8690 二进制、临时库一并删除。
- 第 22 轮（22:09–22:31Z）是 32/39：演练库的 id 1 是普通客户 drill1，而写入范围排除了「id 1」，drill1 的追平被挡住，N3、E2b、E2c、E2d、E2 跟着失败；WR 找不到 root 行；MAP 恢复 T 的 notes 时把空串改成了 NULL。处理：排除条件改为只看角色（role ≥ 10），WR 自己建临时的 root（role 100）和管理员行，notes 原样恢复。第 23 轮（22:36–22:56Z）是 37/39：映射被拒绝后，writer 仍能看到本次交接登记的新客户（改为登记的客户也必须在本次范围里）；AV 的「T 上没有建回执表」断言过时了（T 的 side 文件会建一张空表，改为断言回执 0 行）。日志在 `F:\fluxgate-build-tmp\cutover-95\reports\run2{2,3}-drill.log`（不入库）。

这一轮新增或改了断言的实验（其余实验断言不变，结果见 `run24-results.txt`）：

| 实验 | 验证什么 | 第 24 轮结果 |
|---|---|---|
| PRIV | 三边的权限目录断言（含 definer 和导入角色）；QA M3：收紧 PUBLIC 不影响其他登录角色 | PASS：T 0/35、N-old 0/118、S-old 0/6 不符。收紧之前建的应用角色 `fg_app_extra`：T 上读到 1/1 行、N-old 上读到 3/3 行（行级安全的放行策略），两边都能建临时表，apply 输出把它列为保留 |
| WR | QA H1：范围生效时 writer 的行权限 | PASS：写入状态 `new_frozen`、绑定本次交接 id、`frozen` 为真；范围 4 个 T 用户，writer 看到 4 个 N-old 用户。改 root（role 100）、管理员、范围外客户都是 UPDATE 0；给 root 插 key 报「violates row-level security policy」；给已导入的 T 用户调 `register_t_user` 被拒；改范围里的客户 UPDATE 1；三行数据前后不变，临时行已删 |
| MAP | QA H2：只按 id 映射 | PASS：N-old 上已有 `t2a-6`、T 上把这个客户的 notes 改成 `new-api:1`：替身退出 0，占名用户和 id 1 的密码都没变，新客户建成 `t2a-6-<6 位十六进制>`，靠登记表映射。给 drill1 多加一条用户回执：`rollback.sh` 退出 3（`refuse|t:2|receipts>1`），状态 `new_frozen`，本次范围 0 行，writer 看到 0 行 |
| E2b | 核对器读不到（M1 之后只记分类） | PASS：源端 DSN 密码错误，退出 6，分类 `auth_failed`，落盘文件里没有原始报错；撤掉 SELECT 时核对器报 permission denied |
| E2c | QA M1：6 种畸形 DSN | PASS：URL、无 scheme、URL 密码里带 `@`、无 scheme 带 `/`、无 scheme 带空格、URL 带 `/`，`rollback.sh` 都退出 6，状态 `new_frozen`。分类是 `dsn_invalid`，带 `@` 的那种是 `verifier_failed`（这种写法下核对器没有回显密码）。原始输出里有密码的有 5 种，原始输出只在演练机的临时文件里；`STATE_DIR`（含 `release.log`）和证据里含密码的文件数都是 0，私有临时目录都已删除 |
| E2 | 正常回放；QA M4 | PASS：同第 19 轮的全部断言（核对器两次退出 0、幂等、4 个客户对账为空、163 笔扣费 = 163 条 `reverse:` 日志、余额相等、relay 由 N-old 应答）。归档后 N-old 写入状态是 `archived`、`frozen` 为假，writer 看到 0 行 |
| D | 直接回滚；写入状态 | PASS：交接后写入状态 `new_writable`（`frozen` 假），回滚归档后 `archived`（`frozen` 假） |
| N4、R2 | 中断后的补归档；写入状态 | PASS：补归档后都是 `archived`、`frozen` 假；残留文件的归档（没有记录，id 为 `norecord-…`）也是 `archived` |
| R3、R3d、R3o | Redis 读不到就是未知 | PASS：回滚（密码错、Redis 停掉）退出 5，T 不封存；drain 时 S-old Redis 密码错，退出 1，状态 `old_writable`，S-old 不封存；open 时 T Redis 密码错，不开放，状态 `old_frozen` |
| SU | S-old 有基线外的账号 | PASS：handover 退出 1，停在 `old_frozen`，只报 id；日志里没有名字和邮箱；回滚 0 |
| AV | 登录资格接口版本不对就拒绝；导入角色读不到凭据 | PASS：接口改成 `fluxgate-authstate/0`，handover 在导入时退出 1，状态 `old_frozen`，T 用户数不变、回执 0 行；`cutover_import_ro` 读 `users.password`、`users.access_token`、`two_fas.secret` 都被拒，能读登录资格视图 |

### 2.1 第 19 轮（31/31 通过）

- 运行：2026-12-21T19:05–19:18Z，`bash drill/run-drill.sh <repo>`。用的是提交时的候选文件，`artifacts.sha256` 33 项。
  - 准备依次是 `setup.sh`、`compose.yml`、`seed-newapi.sql`、`sold-seed.sh`、`t-up.sh`。
  - gateway 的 `cutover-replay` 从 `7fd8690` 的源码构建：在 F: 上用 golang:1.27.4-alpine 容器编译，sha256 `564a6972c73b7168f61fdcc134175ab5da4e82d0f687dab07989ed6c62339419`，CI 全绿。演练里只把它当只读核对器用；它不是追平工具，不作为切流工具验收（QA）。
- **哪些是替身，哪些是真实工具**：
  - 导入用替身 `drill/fake-import.sh`。
  - 反向追平用替身 `drill/fake-reverse.sh`。替身只以 `cutover_catchup_ro` 身份读 T 的 `t_*` 视图，只以 `cutover_reverse_writer` 身份、在列级授权内写 N-old。
  - 独立核对器用 gateway 的真实工具 `7fd8690`。
  - 用 gateway 真实追平工具做的回滚，**尚未演练**：还没有通过 QA 的 PR 35 版本可以配对，`7fd8690` 和 `d7655f0` 都没过 QA。
- 证据：[`drill/evidence/run19-*`](drill/evidence/)，已脱敏，都在这一个目录里：
  - 结果行 `run19-results.txt`（31 行）
  - 两轮的发布日志 `run19-release.log`
  - 权限目录断言 `run19-priv-check-{t,nold}.txt`
  - 授权前后的 PUBLIC ACL `run19-reverse-apply-*`
  - 正常回放 `run19-e2-rollback.log`、`run19-reverse-and-guard.txt`
  - 四类 E2 证据：成功回放和幂等（`run19-e2-*`）；对账差异（`run19-e2a-*`、`run19-e2q-*`）；读不到库（`run19-e2d-*`、`run19-e2b-*`）；DSN 脱敏（`run19-e2c-*`）
  - 其余每次执行 cutover 和 rollback 的输出、网址清单 `run19-urls.txt`（170 条）、分来源对账 `run19-reconcile.txt`
  
  命中 `password|secret` 的只有「键名 + 长度」的行；`sk-fgaudit-CANARY…` 是故意放进查询串的假 key。逐用户账只导出条数和 diff 行数。
- 演练数据在 2026-12-21T19:18:49Z 销毁：两个 compose 项目 `down -v`（10 个容器、5 个卷），一并删除状态目录、证据原件、演练密钥、DSN 文件、7fd8690 二进制、临时库和演练 CA；没有残留网络。
- 第 17 轮（18:31–18:44Z）是 26/27：N6 的行为正确，断言的 grep 漏了日志里的分号。第 18 轮（18:53–19:04Z）是 26/31：PRIV 的临时表断言被只读默认值抢先拦下，没有测到权限本身；E2a 排在 E2q 后面，前面的完整回放已经把额度写对了，后面几项跟着失败。两轮都修了断言和顺序，脚本行为没有改。日志在 `F:\fluxgate-build-tmp\cutover-95\reports\run1{7,8}-drill.log`（不入库）。

| 实验 | 验证什么 | 第 19 轮结果 |
|---|---|---|
| B | **停容器不等于刷盘**：在一个批量周期内扣费后立即 `docker stop` | PASS：logs 记账 6000 quota，`users.used_quota` 只变了 0（**丢失 6000**）。所以「改配置、固定 sleep、kill」都不算刷盘 |
| P | preflight 在没有 PINS、闸门未关闭时拒绝 | PASS：退出码 1，没有留下阶段标记 |
| RO | 导入工具的来源角色只能 SELECT（N5，L11 部分关闭） | PASS：在 N-old 和 S-old 上，`cutover_import_ro` 先执行 `SET default_transaction_read_only=off` 再 UPDATE，或者执行 `BEGIN READ WRITE`，都报「permission denied for table users」；SELECT 可以读。对照组是库所有者只带会话默认值，同样的语句写成功（UPDATE 0）。这次交接的导入就是用这个角色读的 |
| PRIV | 最小权限（QA 5.2、gateway）：目录断言把 PUBLIC 继承的权限也算进去；实际执行被拒 | PASS：`has_*_privilege` 断言 T 37 项、N-old 72 项，0 不符。TEMP 来自数据库的内置默认（`datacl` 为 NULL：PUBLIC 有 CONNECT 和 TEMPORARY），已从 PUBLIC 收回。先关掉只读默认值再试：ro（两个库）和 reader 建临时表都报「permission denied to create temporary tables」；ro 在 `cutover_ro` 里建表被拒；writer 改 `users.role`、读 `users.password`、删 `tokens` 都被拒，改 `users.quota` 成功（UPDATE 0）；ro 读 `public.users` 被拒，读 `cutover_n3_keys` 成功 |
| G4 | T 在开放前外部不可达 | PASS：T 只发布 `127.0.0.1:18090`；数据库和 Redis 不发布端口；`ss` 只见回环；bridge 容器、N-old 网络、宿主机非回环地址都连不上；启用的 nginx 没有引用 18090；`t_isolated` 通过 |
| H1 | **交接**：两个客户端持续压测；`cutover.sh handover` 在 backup 之后被 `kill -9`；重跑完成；第三次被拒（G5） | PASS：<br>• 第一次运行在 backup 之后被 kill，退出码 137，停在 `old_frozen`；第二次退出 0；第三次和 preflight 都退出 2（已完成）<br>• 只有一条交接记录<br>• N-old 应答 169 次 = N-old 日志 169 行 = S-old 用量 169 行；T 应答 173 次 = T 用量 173 行；两边 `request_id` 交集为 0<br>• 时间顺序：N-old 和 S-old 最后一次写入 19:07:23 ≤ 冻结 19:07:25 < `new_writable_at` 19:08:19 ≤ T 第一次写入 19:08:20<br>• N-old 封存时的账：logs 887250 = used_quota 增量 = quota 减少量 |
| R | 分来源对账（verify 阶段的 `reconcile.sh`） | PASS，14 项全部 OK：导入用户 3、启用 key 3；余额增量 298.2095 = N-old (quota+aff)/500000；负余额 0；冻结余额、累计充值的增量都是 0；历史用量 192 条 = S-old；去重、计费、订阅、支付都没有新增行；管理员 1 = S-old；T 上没有 `users_pw_backup` |
| G2b | 逐用户：T 余额 + 开放后在 T 上的扣费 = N-old 封存时的 (quota+aff)/500000 | PASS：3 个导入用户逐一相等。开放后 T 上的扣费涉及 2 个用户、173 行、1.8165 美元；192 行历史挂在 T 管理员名下，不计费 |
| G7 | 开放后管理域名指向 T，管理域名的 `/v1` 关闭，S-old 已停 | PASS：管理域名 `/v1/messages` 404；`/api/v1/settings/public` 200（T 应答）；T 管理员经管理域名登录成功；S-old `exited restart=no` |
| C | 切流后两个域名的全部网址（`cutover-urls.tsv`） | PASS：170/170，含 N1 新增的 9 行（fluxgate.tech 上 `/files`、POST `/batches`、`/v4/...`、`/rerank` 和一个新的根路径都是 404；`/login/anything`、`/robots.txt` 是 200；管理域名上 `/files`、`/v4/...` 是 404） |
| F | 日志不带查询串（L7） | PASS：带 `CANARY` 的查询串在 access.log 和 error.log 中都是 0 次；其中 15 次带 `?key=` 的登录请求有 8 次被 `limit_req` 拒绝（429），error.log 也没有记录 |
| G | fluxgate.tech 登录限流 | PASS：25 次全部 429（F 已经用掉了配额） |
| G2 | 管理域名登录限流 | PASS：25 次全部 429 |
| H | CSP | PASS：只有一个 CSP 头，基于 nonce，不带 nonce 的内联脚本为 0。第三方脚本域交所有者和安全决定（README §9-11） |
| N3T | 开放后在 T 上改只有 T 才有的字段，逐项报告 | PASS：并发、RPM、专属分组、订阅、平台额度、key 的 5h 限额各改一项，都被 `t-fixed` 报出（客户和字段）。在 T 上注册一个并发 9 的用户，报「registered on T, defaults expected」。全部恢复后检查是干净的 |
| M | 冻结期间的维护站点（I1c） | PASS：`/api/v1/desktop/me` 503（可重试，桌面端不会看到永久性的 404）；`/api/user/self` 404；支付回调 503；`/v1/messages` 503 |
| E | T 有业务写入、**没有钉住反向追平工具**时，回滚必须拒绝（G6） | PASS：退出码 3，状态停在 `new_frozen`，站点保持维护，N-old 仍封存。守卫列出的变化：`usage_logs` +173、`usage_billing_dedup` +173、`api_keys` 和 `users` 的计数与指纹（N3T 之后在 T 上留下的改动和注册用户） |
| N3 | 在 N-old 的临时副本上，追平每漏一项或写错一项，对账都失败 | PASS：对照组通过。下面每一项都失败，而且报到具体的客户和字段：<br>• 漏掉一项（10 项）：状态、余额、扣费、自定义 key、吊销、到期、额度、分组、IP 白名单、注册<br>• 写错（2 项）：额度少 1、多一个 key<br>• 以库所有者身份写 N-old 独有字段（模型限制、用户分组）<br>以 writer 身份写这两个字段，直接被授权拒绝 |
| E2r | 把 `7fd8690` 钉作追平工具 | PASS：退出码 3，状态 `new_frozen`，日志列出 21 个缺少声明的字段；N-old 没有被动过 |
| E2a | 追平漏掉 key 额度 | PASS：发布侧对账报 `n:3 keys`，`rollback.sh` 退出 4（RECONCILE DIFFERENCE），状态 `new_frozen`。核对器也退出 1，报 `field=quota reason=permission_expanded` |
| E2q | QA 的四个负例，由发布侧自己判断 | PASS：缺 key、缺在 T 上注册的用户、额度偏低、多一个 key，`rollback.sh` 都退出 4，状态 `new_frozen`。同一状态下核对器的结果（只记日志）：缺 key、缺用户时退出 1；**额度偏低和多一个 key 时退出 0**，和 QA 说的漏报一致 |
| E2d | 发布侧要读的库停了 | PASS：T 的库停掉时，退出 5（READ ERROR：T database unreadable）；N-old 的库停掉时，退出 5（N-old database unreadable）。两次状态都是 `new_frozen`，之后两个库都重启了 |
| E2b | 核对器读不到 | PASS：源端 DSN 密码错误时，`rollback.sh` 退出 6（VERIFIER FAILED），日志归为「read or database error」，状态 `new_frozen`。撤掉目标端 `cutover_n3_users` 的 SELECT 时，核对器退出 1，报「permission denied for view」；之后恢复了授权 |
| E2c | 畸形 DSN（URL 端口非法、不带 scheme 的 `user:pass@host`） | PASS：两种写法下，核对器的原始输出里都有密码（各 1 次，原始输出不进证据）。`rollback.sh` 退出 6，状态 `new_frozen`；状态目录和证据目录里含密码的文件数为 0 |
| E2 | 正确的 DSN：成功回放、重跑幂等、回滚完成 | PASS：<br>• 追平后、状态还是 `new_frozen` 时，核对器连续两次退出 0，都输出 `reconcile_differences=0`；两次输出相同，N-old 的逐用户账也没变<br>• 回滚时替身第三次运行，N-old 的逐用户账与 E2b 那次完全相同（幂等）；`rollback.sh` 退出 0，状态 `old_writable`<br>• 逐用户对账 4 个客户，diff 为空（含在 T 上注册的用户和自定义 key）<br>• T 开放后的 173 笔扣费 = N-old 173 条 `reverse:` 消费日志；drill 客户在 N-old 的额度 = T 的余额单位<br>• 被停用的客户、key 的到期都带回来了；回滚后 relay 200，由 N-old 应答；重跑返回 0<br>• 替身只用 reader 和 writer 两个角色，这就是最小权限下正常业务回放的证明 |
| N6 | 封存 T 之前排空 | PASS：在 T 的 Redis 里放一个在途计费键，`rollback.sh` 记下等待日志，状态 `new_frozen`，T 仍在运行。删掉这个键之后，日志记录「0 in-flight keys, usage_logs settled」，然后才封存 T |
| L1 | 第二轮：交接后在 T 上只停用 1 个客户（计数和合计都不变），直接回滚必须拒绝 | PASS：退出码 3，状态 `new_frozen`，变化的水位行只有 `users.fp`；恢复该客户状态后，下面 D 的回滚通过（登录、`updated_at` 不计入指纹） |
| D | 第二轮：T 重置后重新交接，在 T 没有业务写入时直接回滚 | PASS：handover 0，rollback 0，状态 `old_writable`；交接记录归档为 `handover.record.<id>`；S-old、N-old 与封存水位一致（含内容指纹）；回滚后经 fluxgate.tech 调用 200，由 N-old 应答；T `exited restart=no` |
| L2 | 回滚后人为放回全部阶段标记，再运行 `cutover.sh handover` | PASS：退出码 1（「state is old_writable … not complete」），状态不变，站点仍是切流前配置；不再打印「complete」 |
| L3 | 删掉状态文件（记录和归档还在）；以及指向一个空的 `STATE_DIR` | PASS：rollback 1、preflight 1、`status` 显示 `state=missing`；空 `STATE_DIR` 上 rollback 1（不会说「没有可回滚的」）；状态文件放回后为 `old_writable` |
| N4 | 推进到 `old_writable` 之后、归档之前被杀 | PASS：preflight 退出 1（「from an earlier attempt is still live」）；`rollback.sh` 退出 0，补做了归档；新一轮交接拿到新 id，它的回滚退出 0 |

第 16 轮（19/19）的证据 `drill/evidence/run16-*` 保留作历史。

## 3. 演练中发现并已修进脚本的问题

1. **停容器会写 `quota_data`**：封存前后的差异显示 `quota_data.sum_quota` 变了。处理：drain-proof 在停容器**之后**再取一份 `newapi-sealed.txt` 作为回滚比对基准，封存差异只允许 `quota_data`。
2. **回滚守卫误报**：管理员登录会写 `audit_logs`。处理：rollback.sh 只比对业务表白名单。
3. **路径级 `add_header` 覆盖 server 级头**：待定接口缺了 `X-Fluxgate-Mode`。处理：在这些 location 里补上。
4. **两层 CSP**：nginx 再加一层 CSP 会和 sub2api 的 nonce CSP 取交集，导致 SPA 白屏。处理：反代的 location 不加 CSP。
5. **`${SUDO:=…}` 覆盖空值**：改为 `${SUDO=…}`，演练可以传空。
6. **CRLF 制品**：PR #30 第一次 `git archive` 带上了 CRLF，发布前的 blob 校验拦住了，**生产无改动**。
7. **实验 B 有时序偶然性**：批量定时器可能恰好在最后一次请求和停容器之间触发。处理：B 最多试 3 次。
8. **nginx reload 是异步的**：reload 后旧 worker 还会短暂按旧配置应答。处理：`wait_mode` 轮询 `X-Fluxgate-Mode`。
9. **（T 方案）进入或离开某个模式时，一次探测不够**（第 11 轮 D）：回滚切回 pre-cutover 后，第一次探测由新 worker 应答，下一次调用却被旧 worker 用维护配置返回 503。处理：`wait_mode` 改为连续 5 次命中才算生效；新增 `wait_not_mode`，同样要求连续 5 次。rollback.sh 在推进到 `old_writable` 之前，先确认维护配置已经不再被应答。
10. **（T 方案）开放时，流量先于状态**（第 10 轮 H1 时间顺序检查）：原来的 `open` 先切站点、再推进到 `new_writable`，T 在记录仍是 `old_frozen` 时已经应答了约 1 秒。当时 N-old、S-old 都已封存，并没有出现第二个写入方，但状态机必须走在流量前面。处理：`open` 改为先写开放水位、推进到 `new_writable`，再切站点；如果在这两步之间被杀，重跑只补做切站点。只有状态是 `new_writable` **且** open 已完成，才算「已完成」（退出码 2）。
11. **（T 方案）sub2api 开启 URL allowlist 后拒绝 http 上游**（`invalid url scheme: http`）。处理：演练 mock 改为 https，用一次性演练 CA；生产 T 不受影响。
12. **（T 方案）T 的网络里解析不到 mock**：mock 接入 T 的网络时缺少别名。处理：`docker network connect --alias mock-upstream`。只影响演练。
13. **（演练导入替身）**：`docker exec -i` 吞掉了 `while read` 循环的输入，只导入了第一个用户；`insert … returning` 在 `psql -At` 下多输出一行命令标签。处理：循环内的调用加 `</dev/null`，psql 加 `-q`。**导入契约要求 gateway 的正式工具也做到幂等，并在演练里以 R、G2b 证明**。
14. **（安全复核 PR41 后）同一次交接的旧文件会被下一次交接沿用**：`p_drain` 在 `sold-sealed.txt` 已存在时不重写，回滚后再次交接会拿上一轮的 S-old 封存水位做比对。处理：回滚成功后把这次交接的所有文件移到 `archive.<handover_id>/`，状态目录只留状态、记录和发布日志。
15. **两个文件里有一个 GBK 字节**（`pool.hardened.conf`、`check.sh` 的「§」）：只影响注释，但不是合法 UTF-8。处理：改成 UTF-8，deploy-check 新增「套件内所有文件都是合法 UTF-8」的检查（用往返比对，因为演练机的 musl `iconv` 遇到非法字节不报错）。
16. **第 13 轮无效**：改了候选文件后没有重新生成 `artifacts.sha256`，preflight 以「candidate artifact hash mismatch」拒绝了全部交接，后续实验连锁失败。这正是 preflight 该做的事；处理：每次改候选文件后先跑 `manifest.sh` 和 deploy-check，再跑演练。
17. **第 14 轮 E2 的检查顺序**：先发了一次经 N-old 的调用（N-old 记账 5250 quota），再读演练客户的余额合计，于是和 T 的折算差 5250。逐用户对账本身为空（正确）。处理：先读余额、再发调用。
18. **删除演练数据时残留 T 的网络**：mock 经 `docker network connect` 接入 T 的网络，`compose down` 不会删除仍被外部容器接入过的网络。处理：销毁脚本最后单独 `docker network rm`，并清空 nginx 日志。

## 4. 演练覆盖不到的部分（需要在 gateway 交付后补演）

- **正式导入命令**（`GATE_IMPORTER`）：演练用的是替身。gateway 交付后，替换 `PIN_IMPORTER_PATH` 和 sha256，重跑 H1、R、G2b。在拿到这份证据前，闸门保持阻塞。
- **反向追平**（`GATE_REVERSE_TOOL`）：正式工具未交付。`rollback.sh` 的后半段已接好，演练 E2 用替身 `drill/fake-reverse.sh` 跑通。替身不覆盖有限额 key 的剩余额度、订阅、支付订单、充值、兑换码、邀请账本和「在 T 上注册的用户」之外的身份绑定；正式工具交付后替换 `PIN_REVERSE_TOOL_PATH` 和 sha256，重跑 E、E2。在拿到这份证据前，闸门保持阻塞。
- **上游 OAuth 在 T 上重新授权**：演练用 apikey 类型的 mock 账号代替，生产由所有者在 T 的管理端操作（README §4.6）。
- **管理员合规确认**：演练里用的是只限演练的 fixture（`lib-drill.sh` 的 `s2_fixture_compliance`）；生产 T 须由所有者本人确认。
- **Google 回调新增 → 并存 → 恢复**：需要测试用 OAuth 客户端和所有者的控制台操作（README §4.5）。
- 桌面登录、公开价格接口、web 改接 sub2api 后的首页：都等契约（ROUTES.md §5 复验矩阵）。
