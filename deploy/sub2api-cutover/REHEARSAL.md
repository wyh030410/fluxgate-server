# 演练记录

所有演练都在本地 F: 盘上进行，**没有在生产主机上做过**：
- WSL2 发行版 `fg-cutover95`，磁盘在 `F:\fluxgate-build-tmp\cutover-95\wsl\`
- compose 项目 `fgcut95`，端口 14210–14218，只绑 127.0.0.1
- 只有合成数据（`*@canary.test`）
- 密钥每次运行时生成，存在发行版内的 `/root/drill/.env`，不入库

镜像与现网一致：
- sub2api 用现网 digest `2fae951d…`（0.2.26）
- new-api 用现网二进制（sha256 `1f63760f…`），放在上游基础镜像上
- 上游模型是 nginx mock，每次调用固定返回 1000 输入 + 500 输出 token

脚本与生产用的是**同一份** `scripts/*.sh`，只通过 `drill/drill.env` 覆盖容器名、端口和 nginx 路径。

## 1. 备份与隔离恢复演练（真实生产数据，2026-12-21）

| 项 | new-api | sub2api |
|---|---|---|
| 备份时间（UTC） | 2026-12-21T12:23:09Z | 2026-12-21T12:23:10Z |
| 方式 | `pg_dump -Fc --serializable-deferrable`，容器内 `ionice -c3 nice -n19`，经管道交给 gpg 加密（公钥指纹 `0E46CFC9…FD397E`），明文从不落盘 | 同左 |
| 文件 | `newapi-20261221T122309Z.dump.gpg`，123,009 字节 | `sub2api-20261221T122310Z.dump.gpg`，375,668 字节 |
| 密文 sha256 | `8136243f…` | `03d94d04…` |
| 明文 sha256 | `d67540fd…` | `d00ec06c…` |
| 一致性（dump 前后业务计数相同） | yes | yes |

- 位置：`/home/ubuntu/backups/pre-sub2api-r1.J1epCdVp/`，目录 0700，文件 0600，在 web 目录和 compose 目录之外。目录内有 MANIFEST，记录时间、大小、两种 hash 和指纹。
- 私钥只在 `F:\fluxgate-build-tmp\cutover-95\restricted\gnupg`（ACL 仅当前用户可访问），**不在服务器上**。
- 恢复演练（`scripts/restore-drill.sh`）：
  - 在 F: 上解密，经 stdin 交给一次性 postgres。该容器在 `--internal` 网络上，不开端口。
  - `pg_restore --exit-on-error --no-owner` 两库都成功。
  - 解密后的明文 sha256 与 MANIFEST 一致。
  - `sql/*-counts.sql` 的全部表计数和业务指标与备份时**完全相同**：
    - new-api：29 用户，36 key（18 有效、18 软删），`logs.max_id` 500，0 条充值
    - sub2api：1 用户，1 key，`usage_logs.max_id` 485，485 条去重记录
  - 演练容器和卷在 2026-12-21T12:28:49Z 销毁。

## 2. 切流与回滚全流程演练（第 8 轮，全部通过）

- 证据：[`drill/evidence/run8-release.log`](drill/evidence/run8-release.log) 和 [`drill/evidence/run8-urls.txt`](drill/evidence/run8-urls.txt)（2026-12-21T13:18–13:20Z）。已脱敏，grep `password|secret|sk-fgaudit|Bearer` 结果为 0。
- 第 5 轮已全部通过。第 6、7 轮暴露了两个演练本身的问题（见 §3 第 7、8 条），修复后第 8 轮全部通过。第 1–7 轮的日志在 `F:\fluxgate-build-tmp\cutover-95\reports\drill-run*.log`。

| 实验 | 验证什么 | 第 8 轮结果 |
|---|---|---|
| B | **停容器不等于刷盘**：在一个批量周期内扣费后立即 `docker stop` | PASS：logs 记账 6000 quota，`users.used_quota` 只变了 0，**丢失 6000**（第 1–5 轮每轮丢失 30000）。因此「改配置、固定 sleep、kill」都不能算刷盘 |
| P | 预检（preflight）在闸门未关闭时拒绝 | PASS：`GATE_*` 未关闭时拒绝 |
| A | 持续压测中冻结 → 排空 → 证明刷盘 → 封存 | PASS：冻结前 2336 次 200，冻结后 3808 次 503，没有其他状态码。封存后 logs = `users.used_quota` = 用户额度下降 = `tokens.used_quota` = **4,672,000**。两条刷盘规则都走到了：A 是排空后静默，E 前的排空是排空后的定时刷盘 |
| A2 | 旧写入方被封存 | PASS：new-api 已退出，`restart=no` |
| C | 切流后 47 条网址预期 | PASS：47/47 |
| F | 访问日志不带查询串 | PASS：带 `?key=CANARY…` 的请求在 access.log 中出现 0 次 |
| G | fluxgate.tech 登录限流 | PASS：25 次登录中 17 次 429（8 次 401） |
| G2 | 管理域名登录限流 | PASS：25 次登录全部 429 |
| H | CSP | PASS：只有一个 CSP 头，基于 nonce，不带 nonce 的内联脚本为 0。**发现**：sub2api 自带的 CSP 允许第三方脚本域（cloudflare challenges/insights、alicdn、腾讯验证码、stripe、airwallex），交安全决定 |
| D | 新侧首次写入前回滚 | PASS：回滚退出码 0，业务数据与封存水位一致，回滚后中转返回 200，new-api 健康且 `restart=always` |
| E | 新侧写入后回滚必须拒绝 | PASS：在 sub2api 创建 api_key 成功（200）后，回滚以**退出码 3** 拒绝，站点保持维护模式 |

## 3. 演练中发现并已修进脚本的问题

1. **停容器会写 `quota_data`**：封存前后的差异显示 `quota_data.sum_quota` 从 27,766,000 变为 27,768,000。处理：drain-proof 在停容器**之后**再取一份 `newapi-sealed.txt` 作为回滚比对基准，封存差异只允许 `quota_data` 一项。
2. **回滚守卫误报**：管理员登录会写 `audit_logs`。处理：rollback.sh 只比对业务表白名单（users、api_keys、usage_logs、计费、支付、订阅、兑换、身份、幂等等 21 张表）。
3. **路径级 `add_header` 覆盖 server 级头**：待定接口缺了 `X-Fluxgate-Mode`。处理：在这些 location 里补上。
4. **两层 CSP**：nginx 再加一层 CSP 会和 sub2api 的 nonce CSP 取交集，导致 SPA 白屏。处理：反代的 location 不加 CSP，配置里有注释说明。
5. **`${SUDO:=…}` 覆盖空值**：改为 `${SUDO=…}`，演练可以传空。
6. **CRLF 制品**：PR #30 第一次 `git archive` 带上了 CRLF，发布前的 blob 校验拦住了，**生产无改动**。改用 `git -c core.autocrlf=false archive` 重建，坏包保留在 `site-ca0cb5a.rejected-crlf`。
7. **实验 B 有时序偶然性**（第 6 轮）：批量定时器可能恰好在最后一次请求和停容器之间触发，这次就看不到丢失。处理：B 最多试 3 次，每次 3 个请求，只要观察到一次丢失就足以证明「停容器不等于刷盘」。
8. **nginx reload 是异步的**（第 7 轮）：reload 后旧 worker 还会短暂用旧配置应答，所以 E 的新侧写入被维护配置以 404 挡了下来，回滚守卫按「无写入」放行，这本身是正确的。处理：`lib.sh` 新增 `wait_mode`，轮询 `X-Fluxgate-Mode` 直到新配置生效（最多约 15 秒）；`cutover.sh freeze/open` 和 `drain-proof.sh` 改用它，否则生产上也可能误判；E 现在要求新侧写入返回 200 才算有效。

## 4. 演练覆盖不到的部分（需要在 gateway 交付后补演）

- 导入（`cutover.sh import`）：gateway 的导入工具尚未交付。gateway 分支 4a49b0a / 38e13c8 只有预检转换器，而且要求邮箱，29 个用户里有 28 个会失败；不迁余额和密码；4a49b0a 不处理 `deleted_at`。
- 按用户对账：`reconcile.sh` 已写好，等导入工具交付后才能端到端演练。
- 首次新侧写入之后的反向追平：工具未就绪。**这是切流的阻塞项**（README §4.3）。
- 桌面登录、公开价格接口、web 改接 sub2api 后的首页：都等契约。
