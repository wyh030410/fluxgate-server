# Server 安全与性能审计（2026-12-08）

范围：`src/new-api` 中 Fluxgate 自有代码（桌面登录：`controller/desktop.go`、`service/desktop_auth.go`、`middleware/desktop_auth.go`、`model/desktop_auth.go`、`router/desktop-router.go`、`/login` 前端跳转），以及与之相关的 new-api 全局设置（可信代理、CORS、会话密钥、限流、日志、错误映射）和 `deploy/` 配置。

未深入审计：
- `src/new-api` 的其余上游代码。它与上游 revision 一致，这里只抽查了与桌面登录相关的部分。
- `src/sub2api`（与上游一致，未改动）。
- subscriptions、billing/fallback、usage、媒体任务、handoff。这些由另一个 worker 负责，本次只记录发现，不改动。

排序按“影响 × 风险”。影响 / 风险 / 修复成本取 高、中、低。位置是本分支提交后的行号。

## 一、已在本分支实施

| # | 位置 | 问题 | 影响 | 风险 | 成本 |
| --- | --- | --- | --- | --- | --- |
| F1 | `router/desktop-router.go:33-34`、`middleware/desktop_auth.go:69-79` | 匿名的 `POST /api/v1/desktop/token`（含每小时一次的 refresh）和 `POST /api/v1/desktop/workbench/keys/revoke` 原来用 `CriticalRateLimit`。这个限流按 IP 计数，而且与登录、2FA、`/api/user/auth/refresh`、注册、找回密码等**共用一个桶**（默认 20 次 / 20 分钟，`middleware/rate-limit.go:128-129` 的 key 是 `"CT"+IP`）。同一出口 IP 后面的多个用户，或者一个频繁刷新控制台的用户，会让桌面端 refresh 拿到 429。反过来，桌面端的重试也会把同 IP 的网页登录锁住。 | 中高：可用性问题，桌面端可能会掉登录 | 高：NAT、办公网场景常见 | 低 |
| F2 | `router/desktop-router.go:28-34` | 这两个匿名接口直接用 `common.DecodeJson` 读请求体，没有大小上限，而其他匿名接口都挂了 `AnonymousRequestBodyLimit`（默认 512 KB）。未登录的请求可以让服务读入并解析任意大小的 JSON。 | 中：内存与 CPU 放大 | 中 | 低 |
| F3 | `deploy/new-api/.env.example`（新增） | `deploy/new-api` 没有 `.env` 模板。`SESSION_SECRET` 为空时，new-api 每次启动都会随机生成（`common/constants.go:35`，`common/init.go:53-66`）：一是每次重启所有人都会被登出，二是 `CRYPTO_SECRET` 未设置时会沿用这个值，用随机值加密存储的数据在重启后就无法解密。 | 中 | 低（生产应已配置，这里只是补文档） | 低 |

F1 与 F2 的测试在 `router/desktop_login_test.go` 中：
- `TestDesktopTokenRateLimitHasItsOwnBucket`：共享的 critical 桶用尽后，桌面 token 接口仍然可用；桌面桶用尽后，token 与 workbench revoke 返回 429 和 `Retry-After`。
- `TestDesktopAnonymousRoutesCapRequestBody`：请求体超过上限时返回 413；正常大小的授权码兑换不受影响。

撤掉修复后，这两个测试都会失败（已验证）。

F1 与 F2 不改变正常请求的 API 契约，也不改变数据模型。改动后：
- 桌面桶的阈值仍然沿用 `CRITICAL_RATE_LIMIT_ENABLE` 和 critical 的阈值，只是不再与网页登录共用一个桶。
- 只有超过 `ANONYMOUS_REQUEST_BODY_LIMIT_KB` 的请求体会收到 413，响应不带 JSON 体。合法客户端的请求体都在 1 KB 以内。

## 二、需产品 / 运维决策（未实施）

| # | 位置 | 问题 | 影响 | 风险 | 成本 |
| --- | --- | --- | --- | --- | --- |
| D1 | `service/desktop_auth.go:535-546`、`controller/desktop.go:181-188` | `studio_claude` 中转 key 不限额度（`UnlimitedQuota`），永不过期，而且在桌面登出、桌面会话吊销、改密码、管理员“全部登出”之后**仍然有效**。只有删除该 token 才会失效。设备丢失或 key 泄露时，会一直消耗用户余额。`docs/DESKTOP-LOGIN.md` 写的是“改密码会撤销访问”，这只适用于桌面会话，不适用于这个 key。 | 高 | 中 | 中：要决定 key 的生命周期是否与会话绑定，这会改变客户端契约 |
| D2 | 桌面登录全链路 | 没有审计日志：授权码兑换（登录）、refresh token 重放导致的吊销、登出、key 签发与轮换都没有记录（AGENTS.md 的 OWASP 要求认证事件可追溯）。要决定审计类别，以及这些事件是否出现在用户的“安全日志”页面。 | 中 | 中 | 中 |
| D3 | 无 | 用户无法查看或吊销自己的桌面会话（没有 UI 或 API）。 | 中 | 低 | 中 |
| D4 | `service/desktop_auth.go:581-603` | workbench key 的 `install_id` 取自请求体，没有与会话的 `install_id_hash` 绑定。一个桌面会话可以为任意 install_id 签发 key，上限是 `MaxUserTokens`，而且只限本人账号。要绑定就得改契约。 | 低 | 低 | 低 |
| D5 | `deploy/new-api/docker-compose.yml:14-16` | 建议改成 `${SESSION_SECRET:?}`、`${PG_PASSWORD:?}`、`${REDIS_PASSWORD:?}`，缺少变量时 `docker compose config` 会直接失败。这会改变部署行为，需要先确认生产 `.env` 齐全。 | 中 | 低 | 低 |
| D6 | `deploy/nginx/fluxgate` | 没有 HSTS，也没有 `X-Content-Type-Options` 等通用安全头。HSTS 一旦下发很难撤回，需要运维确认。 | 低中 | 低 | 低 |

## 三、未实施的技术项（低收益或需要改表）

| # | 位置 | 问题 | 影响 | 风险 | 成本 |
| --- | --- | --- | --- | --- | --- |
| T1 | `model/desktop_auth.go:108-111`、`44-63` | `desktop_sessions` 永不清理。过期的授权码只在签发新码时顺带删除。要高效清理会话，需要给 `session_expires_at` 加索引，这属于改表。 | 低中（表持续增长） | 中 | 中 |
| T2 | `service/desktop_auth.go:300-345` | 授权码兑换的“消费 → 建会话 → 回写 session_id”三步不在同一事务里。如果码在建会话和回写之间被重放，产生的会话不会被吊销；如果建会话失败，码已经作废，用户需要重新登录。 | 低 | 低 | 中 |
| T3 | `service/desktop_auth.go:521-528` | `MaxUserTokens` 检查是先读后写（TOCTOU），并发时可能超出几个。已有每用户限流兜底。 | 低 | 低 | 中 |
| T4 | `model/desktop_auth.go:131-141` | refresh token 重放检测只回溯一代，更早的旧 token 会被当作无效，但不会触发吊销。 | 低 | 低 | 中（需要表结构） |
| T5 | `service/desktop_auth.go:688-707` | catalog 和 public settings 文件在每个请求里都读盘、解析一次，`/api/v1/settings/public` 还是匿名接口。已有全局 API 限流。可以按 mtime 缓存。 | 低 | 低 | 低 |
| T6 | `controller/desktop.go:342` | workbench revoke 解析 `Authorization` 时只认大小写严格的 `"Bearer "`，与 `middleware/auth.go:345` 的 `authorizationToken` 不一致。 | 低 | 低 | 低 |
| T7 | `model/desktop_auth.go:231-235` | 替换 key 时，旧 token 的 Redis 缓存在事务提交后才失效。其他写路径都是先 fence 再改（`model/token_cache.go:53`），这里存在极短的窗口，被删的 token 仍可能命中缓存。 | 低 | 低 | 低 |
| T8 | `service/desktop_auth.go:320`、`395` | 授权码兑换时，access token 的过期时间没有截断到会话过期时间（refresh 时有截断）。只有 `DESKTOP_SESSION_TTL_SECONDS` 小于 access TTL 这种配置下才会出现。 | 低 | 低 | 低 |
| T9 | `middleware/cors.go:9-16`（上游） | relay 与 dashboard 路由用的是 `AllowAllOrigins` + `AllowCredentials`。实际下发的是 `ACAO: *`，浏览器不会附带凭据，而且这些接口用 Bearer 认证，所以风险低。 | 低 | 低 | — |
| T10 | `main.go:201-206`（上游） | `ENABLE_PPROF=true` 时 pprof 监听 `HOST:8005`，`HOST` 为空时监听所有网卡。compose 没有发布这个端口。 | 低 | 低 | — |

## 四、已检查、未发现问题

- **可信代理**：`middleware/trusted_proxies.go` 默认只信任回环和私网地址。nginx 用 `$proxy_add_x_forwarded_for` 追加 XFF，gin 取最右侧不可信的地址，因此客户端伪造 XFF 绕不过 IP 限流。
- **日志脱敏**：`middleware/logger.go:37-39` 对 `/oauth/` 路径的查询串做了脱敏。桌面 token 接口的请求体和响应不进日志。`WriteDesktopError` 对内部错误只返回通用的 `DESKTOP_INTERNAL_ERROR`，不泄露细节。
- **会话失效**：用户的状态、角色、分组变化，改密码和删除用户都会递增 `auth_version`（`model/user.go:820-830`、`1001-1026`、`1217`），桌面会话随之失效。
- **授权码与 refresh token**：都用 CAS 防并发重放（`model/desktop_auth.go:93`、`148-163`）。PKCE 用常量时间比较。所有 secret 只存 SHA-256。
- **同意页**：用 nonce CSP，`frame-ancestors 'none'`，`no-store`。`html/template` 会对注入到 JS 的参数做转义。非法的 `client_id` 或 `redirect_uri` 不会被重定向。
- **决策接口**：用 Bearer 认证，不吃 cookie，因此不受 CSRF 影响，并拒绝个人访问令牌。
- **前端跳转**：`/login?redirect=` 经过 `sanitizeAuthRedirect` 校验，限定为同源。
- **数据库访问**：桌面相关查询都命中唯一索引或普通索引，没有发现 N+1。

## 五、范围外区域的观察（只记录）

- 桌面端会调用 `GET /api/v1/desktop/subscriptions`、`GET|PUT /api/v1/desktop/billing/fallback`、`GET /api/v1/desktop/usage/*` 和 `/studio/v1/media/tasks`，这些在当前分支都还没有实现（会落到 404）。实现时建议：
  - 统一挂在 `DesktopSessionAuth` 之下
  - 所有查询都用会话里的 user id 限定范围，不接受请求里传入的 user id
  - `PUT billing/fallback` 加上每用户限流
- `grant_type=handoff` 目前返回 `unsupported_grant_type`。实现时码必须一次性、短时效、与客户端绑定，并且走 F1 的桌面限流桶。
