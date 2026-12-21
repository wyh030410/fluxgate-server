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

## 2. 交接与回滚演练（T 方案，第 12 轮，15/15 通过）

- 运行：2026-12-21T16:12–16:18Z，`bash drill/run-drill.sh <repo>`。准备工作依次是 `setup.sh`、`compose.yml`、`seed-newapi.sql`、`sold-seed.sh`、`t-up.sh`。
- 证据：[`drill/evidence/run12-*`](drill/evidence/)。包括：
  - 结果行 `run12-results.txt`
  - 两轮的发布日志 `run12-release.log`
  - 两条交接记录
  - 源快照
  - 分来源对账 `run12-reconcile.txt`
  - 47 条网址 `run12-urls.txt`
  - H1 的逐请求记录 `run12-h1-load.txt`
  - 每次执行 cutover 和 rollback 的输出

  已脱敏：命中 `password|secret` 的只有「键名 + 长度」行，没有任何值。
- 演练数据在 2026-12-21T16:19:02Z 销毁：两个 compose 项目 `down -v`（10 个容器、5 个卷、网络全部删除），状态目录、证据原件、演练密钥和演练 CA 一并删除。只保留渲染出来的 nginx 配置和静态站点副本，二者都不含数据。

| 实验 | 验证什么 | 第 12 轮结果 |
|---|---|---|
| B | **停容器不等于刷盘**：在一个批量周期内扣费后立即 `docker stop` | PASS：logs 记账 6000 quota，`users.used_quota` 只变了 0（**丢失 6000**）。所以「改配置、固定 sleep、kill」都不算刷盘 |
| P | preflight 在没有 PINS、闸门未关闭时拒绝 | PASS：退出码 1，没有留下阶段标记 |
| G4 | T 在开放前外部不可达 | PASS：<br>• T 只发布 `127.0.0.1:18090`，数据库和 Redis 不发布端口<br>• `ss` 只见回环<br>• bridge 网络的容器连宿主机网关 18090：不通<br>• 从 N-old 的网络解析不到 T 的应用和数据库：不通<br>• 宿主机非回环地址 18090：不通<br>• 启用的 nginx 中没有任何站点引用 18090<br>• `t_isolated` 通过 |
| H1 | **交接**：两个客户端持续压测；`cutover.sh handover` 在 backup 阶段完成后被 `kill -9`；重跑完成；第三次运行被拒（G5） | PASS：<br>• 第一次退出码 137，停在 `old_frozen`（已完成 preflight、freeze、drain、backup）<br>• 重跑退出码 0；第三次 handover 和单独的 preflight 都返回退出码 2（已完成）<br>• 只有**一条**交接记录（一个 `handover_id`、一个 `new_writable_at`）<br>• N-old、S-old 都是 `exited restart=no`<br>• 请求结果：N-old 应答 152 次 200 = N-old 日志 152 行 = S-old 用量 152 行；T 应答 163 次 200 = T 用量 163 行；维护 503 共 619 次；其他状态码 0<br>• **request_id 交集**：N-old 与 T 为 0，S-old 与 T 为 0<br>• 时间顺序：N-old 最后写入 16:13:11，S-old 最后写入 16:13:12，冻结 16:13:13，`new_writable_at` 16:13:45，T 首次写入 16:13:45<br>• N-old 封存后的账本：logs = used_quota = 额度下降 = token 用量 = 798,000 |
| R | 分来源对账（verify 阶段的 `reconcile.sh`） | PASS，14 项全部 OK。<br>N-old → T：<br>• 导入用户 3、启用 key 3<br>• 余额增量 298.388 = N-old (quota+aff)/500000<br>• 负余额 0；冻结余额、累计充值增量 0<br>S-old → T：<br>• 历史用量 175 条 = S-old `usage_logs`<br>• 去重表、去重归档、计费流水、订阅、支付订单的新增行都是 0<br>其他：<br>• T 管理员 1 = S-old 管理员 1<br>• `users_pw_backup` 不存在 |
| G2b | 逐用户：T 余额 + 开放后在 T 上的扣费 = N-old 封存时的 (quota+aff)/500000 | PASS：3 个导入用户逐一相等，0 个不同。开放后 T 上的扣费为 2 个用户、163 行、1.7115 美元；历史 175 行挂在 T 管理员名下，不产生扣费 |
| G7 | 开放后管理域名指向 T，管理域名的 `/v1` 关闭，S-old 已停 | PASS：管理域名 `/v1/messages` 返回 404；`/api/v1/settings/public` 返回 200（由 T 应答）；T 管理员经管理域名登录成功；S-old `exited restart=no`；T 端口仍只在回环 |
| C | 切流后 47 条网址 | PASS：47/47（**路由演练通过，契约未验**，见 ROUTES.md） |
| F | 访问日志不带查询串 | PASS：带 `CANARY` 的查询串在 access.log 中出现 0 次 |
| G | fluxgate.tech 登录限流 | PASS：25 次登录中 17 次 429（8 次 401） |
| G2 | 管理域名登录限流 | PASS：25 次全部 429 |
| H | CSP | PASS：只有一个 CSP 头，基于 nonce，不带 nonce 的内联脚本为 0。sub2api 自带的 CSP 允许第三方脚本域，交所有者和安全决定（README §9-11） |
| E | T 有业务写入后回滚必须拒绝（G6） | PASS：<br>• 回滚退出码 3，状态停在 `new_frozen`，站点保持维护，N-old 仍封存<br>• 守卫列出的变化：`usage_logs` +163、`usage_billing_dedup` +163、余额合计下降<br>• 反向追平工具未交付，所以这里只能停住（README §4.7） |
| D | 第二轮：T 重置后重新交接，然后在 T 没有业务写入时直接回滚 | PASS：<br>• handover 退出码 0，rollback 退出码 0，状态回到 `old_writable`<br>• 交接记录归档为 `handover.record.<id>`，没有活动记录<br>• S-old、N-old 与各自的封存水位一致<br>• 回滚后经 fluxgate.tech 调用返回 200，由 N-old 应答<br>• T `exited restart=no`，S-old、N-old 恢复原重启策略 |

第 9–11 轮是 T 方案的调试轮，日志在 `F:\fluxgate-build-tmp\cutover-95\reports\drill-run{9,10,11}.log`，暴露的问题见 §3 第 9–13 条。第 8 轮是旧方案（导入现网 S-old 库），该方案已被否决，证据 `drill/evidence/run8-*` 只作历史保留。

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

## 4. 演练覆盖不到的部分（需要在 gateway 交付后补演）

- **正式导入命令**（`GATE_IMPORTER`）：演练用的是替身。gateway 交付后，替换 `PIN_IMPORTER_PATH` 和 sha256，重跑 H1、R、G2b。在拿到这份证据前，闸门保持阻塞。
- **反向追平**（`GATE_REVERSE_TOOL`）：工具未交付。交付后在 E 的状态（`new_frozen`，T 有写入）上接着跑回放和对账。在拿到证据前保持阻塞。
- **上游 OAuth 在 T 上重新授权**：演练用 apikey 类型的 mock 账号代替，生产由所有者在 T 的管理端操作（README §4.6）。
- **管理员合规确认**：演练里用的是只限演练的 fixture（`lib-drill.sh` 的 `s2_fixture_compliance`）；生产 T 须由所有者本人确认。
- **Google 回调新增 → 并存 → 恢复**：需要测试用 OAuth 客户端和所有者的控制台操作（README §4.5）。
- 桌面登录、公开价格接口、web 改接 sub2api 后的首页：都等契约（ROUTES.md §5 复验矩阵）。
