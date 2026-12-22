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

## 2. 交接与回滚演练（T 方案，第 16 轮，19/19 通过）

- 运行：2026-12-21T17:30–17:35Z，`bash drill/run-drill.sh <repo>`（提交时的候选文件，`artifacts.sha256` 26 项）。准备工作依次是 `setup.sh`、`compose.yml`、`seed-newapi.sql`、`sold-seed.sh`、`t-up.sh`。
- 证据：[`drill/evidence/run16-*`](drill/evidence/)。包括：
  - 结果行 `run16-results.txt`（19 行，每个实验一行）
  - 两轮的发布日志 `run16-release.log`
  - 两条交接记录（第一轮带 `reverse_*` 追平摘要）
  - 源快照、分来源对账 `run16-reconcile.txt`
  - 两个域名的 161 条网址 `run16-urls.txt`
  - H1 的逐请求记录 `run16-h1-load.txt`
  - 反向追平和守卫的摘要 `run16-reverse-and-guard.txt`（逐用户账只导出条数和 diff 行数，不导出邮箱和密码的 md5）
  - 每次执行 cutover 和 rollback 的输出

  已脱敏：命中 `password|secret` 的只有「键名 + 长度」行和日志里的单词 password；`sk-fgaudit-CANARY…` 是故意放进查询串的假 key。
- 演练数据在 2026-12-21T17:36:26Z 销毁：两个 compose 项目 `down -v`（10 个容器、5 个卷），状态目录、证据原件、演练密钥和演练 CA 一并删除；17:36:37Z 删除残留的 T 网络（mock 经 `network connect` 接入，`down` 不删它）和 nginx 日志。只保留渲染出来的 nginx 配置和静态站点副本，二者都不含数据。
- 第 12 轮此前记作「15/15」是笔误：那一轮共 14 个实验，`run12-results.txt` 14 行，全部 PASS。第 13 轮无效（演练前没有重新生成 `artifacts.sha256`，preflight 正确地拒绝了全部交接），第 14 轮 18/19（E2 的检查脚本先发了一次经 N-old 的请求、后读余额，多出 5250 quota；回滚本身正确），修正检查顺序后，第 15 轮 19/19；随后把 `reverse.done` 的字段名改掉（`newapi_caughtup_sha256` 会被 gitleaks 当成 API key），用改后的脚本重跑第 16 轮，19/19，证据取自第 16 轮。

| 实验 | 验证什么 | 第 16 轮结果 |
|---|---|---|
| B | **停容器不等于刷盘**：在一个批量周期内扣费后立即 `docker stop` | PASS：logs 记账 6000 quota，`users.used_quota` 只变了 0（**丢失 6000**）。所以「改配置、固定 sleep、kill」都不算刷盘 |
| P | preflight 在没有 PINS、闸门未关闭时拒绝 | PASS：退出码 1，没有留下阶段标记 |
| G4 | T 在开放前外部不可达 | PASS：T 只发布 `127.0.0.1:18090`；数据库和 Redis 不发布端口；`ss` 只见回环；bridge 容器、N-old 网络、宿主机非回环地址都连不上；启用的 nginx 没有引用 18090；`t_isolated` 通过 |
| H1 | **交接**：两个客户端持续压测；`cutover.sh handover` 在 backup 之后被 `kill -9`；重跑完成；第三次被拒（G5） | PASS：<br>• 第一次退出码 137，停在 `old_frozen`（已完成 preflight、freeze、drain、backup）；重跑 0；第三次 handover 和单独的 preflight 都是 2<br>• 只有**一条**交接记录（一个 `handover_id`、一个 `new_writable_at`）；N-old、S-old 都是 `exited restart=no`<br>• N-old 应答 167 次 200 = N-old 日志 167 行 = S-old 用量 167 行；T 应答 164 次 200 = T 用量 164 行；维护 503 共 1061 次；其他 0<br>• **request_id 交集**：N-old 与 T 为 0，S-old 与 T 为 0<br>• 时间顺序：N-old 最后写入 17:30:59、S-old 17:31:00 ≤ 冻结 17:31:01 < `new_writable_at` 17:31:57 ≤ T 首次写入 17:31:58<br>• N-old 封存账本：logs = used_quota = 额度下降 = token 用量 = 876,750 |
| R | 分来源对账（verify 阶段的 `reconcile.sh`） | PASS，14 项全部 OK：导入用户 3、启用 key 3；余额增量 298.2305 = N-old (quota+aff)/500000；负余额 0；冻结余额、累计充值增量 0；历史用量 190 条 = S-old；去重表、去重归档、计费流水、订阅、支付订单新增 0；T 管理员 1 = S-old 管理员 1；`users_pw_backup` 不存在。导入后 N-old、S-old 与封存水位逐行相同（L11） |
| G2b | 逐用户：T 余额 + 开放后在 T 上的扣费 = N-old 封存时的 (quota+aff)/500000 | PASS：3 个导入用户逐一相等。开放后 T 上的扣费 2 个用户、164 行、1.722 美元；历史 190 行挂在 T 管理员名下，不产生扣费 |
| G7 | 开放后管理域名指向 T，管理域名的 `/v1` 关闭，S-old 已停 | PASS：管理域名 `/v1/messages` 404；`/api/v1/settings/public` 200（T 应答）；T 管理员经管理域名登录成功；S-old `exited restart=no` |
| C | 切流后两个域名的全部网址（`cutover-urls.tsv`） | PASS：161/161。含：new-api 管理接口 31 条和 `/api/uptime/status`、`/api/perf-metrics*` 都是 404；`/v1beta/models?key=`、`/v1/realtime` 401；fluxgate.tech 上 30 条根路径模型接口 404（M1）；管理域名白名单 47 条（SPA、静态文件、`/health`、`/setup/status`、`/api/v1/*` 放行，`/v1`、根路径模型接口、扫描路径 404）；两个域名的 CSP 头带 nonce（L6）。**路由演练通过，契约未验** |
| F | 日志不带查询串（L7） | PASS：带 `CANARY` 的查询串在 access.log 和 error.log 中都是 0 次；其中 15 次带 `?key=` 的登录请求有 8 次被 `limit_req` 拒绝（429），error.log 也没有记录 |
| G | fluxgate.tech 登录限流 | PASS：25 次全部 429（F 已经用掉了配额） |
| G2 | 管理域名登录限流 | PASS：25 次全部 429 |
| H | CSP | PASS：只有一个 CSP 头，基于 nonce，不带 nonce 的内联脚本为 0。第三方脚本域交所有者和安全决定（README §9-11）。**后来的变化（2026-12-22，PR 50）**：fluxgate.tech 的控制台现在有两个 CSP 头，sub2api 的 nonce CSP 加上 nginx 的第二条（强制，按来源放行，见 PLAN §15）；管理域名仍只有一个 |
| M | 冻结期间的维护站点（I1c） | PASS：`/api/v1/desktop/me` 503（可重试，桌面端不会看到永久性的 404）；`/api/user/self` 404；支付回调 503；`/v1/messages` 503 |
| E | T 有业务写入、**没有钉住反向追平工具**时，回滚必须拒绝（G6） | PASS：退出码 3，状态停在 `new_frozen`，站点保持维护，N-old 仍封存。守卫列出的变化：`usage_logs` +164、`usage_billing_dedup` +164、余额合计下降，以及 `users.fp`、`api_keys.fp`（开放后在 T 上停用了 1 个客户、改了 1 个 key 的到期） |
| E2 | **回滚后半段**（M3）：在 E 的状态上钉住替身工具 `drill/fake-reverse.sh`，再运行 `rollback.sh` | PASS：<br>• 退出码 0，状态 `old_writable`，没有活动记录，交接文件移到 `archive.<id>/`<br>• 逐用户对账 3 个客户，`reverse-reconcile.diff` 为空（余额、状态、启用 key 和到期、密码、开放后扣费）<br>• T 开放后的扣费 164 次 = N-old 的追平消费日志 164 条<br>• 演练客户在 N-old 的 quota 合计 148,254,250 = T 余额折算 148,254,250<br>• 在 T 上停用的客户在 N-old 状态为 2（停用）；在 T 上设置的 key 到期已带回<br>• 回滚后经 fluxgate.tech 调用 200，由 N-old 应答；再次运行 `rollback.sh` 返回 0「没有可回滚的」<br>• T `exited restart=no`，N-old、S-old 恢复原重启策略 |
| L1 | 第二轮：交接后在 T 上只停用 1 个客户（计数和合计都不变），直接回滚必须拒绝 | PASS：退出码 3，状态 `new_frozen`，变化的水位行只有 `users.fp`；恢复该客户状态后，下面 D 的回滚通过（登录、`updated_at` 不计入指纹） |
| D | 第二轮：T 重置后重新交接，在 T 没有业务写入时直接回滚 | PASS：handover 0，rollback 0，状态 `old_writable`；交接记录归档为 `handover.record.<id>`；S-old、N-old 与封存水位一致（含内容指纹）；回滚后经 fluxgate.tech 调用 200，由 N-old 应答；T `exited restart=no` |
| L2 | 回滚后人为放回全部阶段标记，再运行 `cutover.sh handover` | PASS：退出码 1（「state is old_writable … not complete」），状态不变，站点仍是切流前配置；不再打印「complete」 |
| L3 | 删掉状态文件（记录和归档还在）；以及指向一个空的 `STATE_DIR` | PASS：rollback 1、preflight 1、`status` 显示 `state=missing`；空 `STATE_DIR` 上 rollback 1（不会说「没有可回滚的」）；状态文件放回后为 `old_writable` |

第 9–11 轮是 T 方案的调试轮，日志在 `F:\fluxgate-build-tmp\cutover-95\reports\drill-run{9,10,11}.log`，暴露的问题见 §3 第 9–13 条；第 13、14 轮见上，问题见 §3 第 14–18 条。第 12 轮的证据 `drill/evidence/run12-*` 保留作对照。第 8 轮是旧方案（导入现网 S-old 库），该方案已被否决，证据 `drill/evidence/run8-*` 只作历史保留。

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
