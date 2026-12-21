# 旧网址路由归属表（new-api → sub2api 单网关）

- 现网列取自阶段 1 的只读核对（2026-12-21，`/etc/nginx/sites-enabled/{fluxgate,pool}` 与 `src/new-api/router/*.go`；生产镜像 new-api `usage-costs-843cd08-no11`，sub2api `0.2.26 / 9494105`，仓库源码 `src/sub2api` 为 0.2.25）。
- 「切流后」一列是候选配置 [`nginx/fluxgate-sub2api.conf`](nginx/fluxgate-sub2api.conf) 的行为，已在隔离演练里逐条实测（`tools/deploy-check/cutover-urls.tsv`，47/47 通过，见 [REHEARSAL.md](REHEARSAL.md)）。**它记录的是候选，不是现网**。
- 参照：web 盘点 `docs/SUB2API-WEB-CUTOVER-DEPENDENCIES.md` @ `22bdfb3`（PR #34 草稿）；gateway 路由表 `tools/sub2api-cutover/routes.json` @ `38e13c8`（PR #35）。两者都只读引用，未合入本分支。
- 承接类别：**静态** = nginx 静态文件；**跳转** = nginx `return 302`（写明目标）；**前端** = sub2api SPA 的前端路由；**sub2api** = 反代到 sub2api 接口；**固定应答** = nginx 直接返回（写明状态码）。
- 服务端桌面回调只接受 `http://127.0.0.1:<port>/callback`（`src/new-api/service/desktop_auth.go:147`）；`fluxgate://` 只在客户端，从不作为服务端回调地址。

nginx 匹配顺序：`=` 精确 → 最长 `^~` 前缀 → 按文件顺序第一条正则 `~` → 最长普通前缀。现网没有 `rewrite`，只有 `return 302`。

## 1. fluxgate.tech

| # | 旧网址 / 前缀 | 现网承接（nginx 规则） | 切流后承接 | 依据 | 需要谁联调 | 状态 |
|---|---|---|---|---|---|---|
| 1 | `/` | 静态 `home.html`（`= /`，sub_filter 注入 gate-v2.js） | 静态 `home.html`，**不再注入** gate-v2.js | gate/fg-auth 基于 new-api 会话 cookie，和 sub2api 的 bearer 令牌不兼容（web 盘点第 25 行） | web | 待定：web 交付改接 sub2api 的 home/fg-auth 后再决定是否注入 |
| 2 | `/models.html` `/docs.html` `/home.html` | 静态（`~ ^/(models\|home\|docs)\.html$`） | 静态 | 不变 | — | 定 |
| 3 | `/theme.css` `/theme.js` `/docs.js` `/brand/*` `/plaza/*` `/favicon.ico` | 静态 | 静态 | 不变 | — | 定 |
| 4 | `/download/*` | 静态（`.exe` 附件下载） | 静态 | 不变 | — | 定 |
| 5 | `/.well-known/acme-challenge/` | 静态（certbot） | 静态 | 证书续期 | — | 定 |
| 6 | `/pricing` `/pricing/*` | 跳转 302 → `/models.html` | 跳转 302 → `/models.html` | 不变 | — | 定 |
| 7 | `/rankings` `/about` | 跳转 302 → `/` | 跳转 302 → `/` | 不变 | — | 定 |
| 8 | `/api/pricing` | new-api（正则 snippet，CORS *） | 固定应答 **503** `pending_contract` | sub2api 没有同形接口；plaza.js 依赖 new-api 的 pricing 格式 | gateway + web | **待定（阻塞）**：gateway 给出公开价格接口契约（单位、币种、缓存类别、分组可见性、未知值）和路径；web 改 plaza 后改为 sub2api |
| 9 | `/api/status` | new-api（同上） | 固定应答 **503** | 同上；home/plaza/fg-auth 用它做品牌和开关 | gateway + web | **待定（阻塞）**：匿名状态接口契约 |
| 10 | `/api/perf-metrics/summary` | new-api（同上） | 固定应答 **404**（`^~ /api/`） | PR #30 起 models.html 带 `no-perf`，不再调用 | — | 定 |
| 11 | `/login` | new-api SPA | 前端（sub2api `/login`） | sub2api 路由表 | web | 定（页面样式归 web） |
| 12 | `/sign-in` | new-api SPA | 跳转 302 → `/login` | 同名页面在 sub2api 叫 login | web | 定 |
| 13 | `/register` | 跳转 302 → `/sign-up` | 前端（sub2api `/register`，是否开放注册由 sub2api 设置决定） | 现网 sub2api `registration_enabled=false` | 所有者 | 待定：切流后是否开放注册（所有者） |
| 14 | `/sign-up` | new-api SPA | 跳转 302 → `/register` | 同上 | web | 定 |
| 15 | `/forgot-password` `/reset` `/user/reset` `/otp` | new-api SPA | 前端（sub2api `/forgot-password` `/reset-password`）；`/reset` `/user/reset` `/otp` 落到 SPA 未知路由 | sub2api 路由表 | web | 待定：web 是否要为旧重置链接加跳转（邮件里的旧链接） |
| 16 | `/oauth/*`（含 `/oauth/oidc` Google 回调、`/oauth/:provider`） | new-api SPA/回调 | 跳转 302 → `/login` | security E1；sub2api 的回调在 `/api/v1/auth/oauth/*/callback` | gateway + 所有者 | 待定：Google 控制台回调地址的改动和回滚（README §4.4） |
| 17 | `/oauth/desktop/authorize` | new-api（服务端渲染授权页） | 固定应答 **503** `pending_contract` | sub2api 没有桌面授权 | gateway + 桌面 | **待定（阻塞）**：桌面登录契约（DESKTOP-LOGIN.md 全部端点）在 sub2api 上实现 |
| 18 | `/api/v1/desktop/*`（token、me、revoke、studio、usage、keys、workbench） | new-api（`/api` 下） | 固定应答 **503** `pending_contract` | 同上；注意它与 sub2api 的 `/api/v1/*` 前缀重叠，候选用更长的 `^~ /api/v1/desktop/` 单独截住 | gateway + 桌面 | **待定（阻塞）**：同上 |
| 19 | `/api/v1/settings/public` | new-api（桌面公开设置） | sub2api（同路径，sub2api 的匿名设置） | **同路径不同语义**：桌面客户端按 new-api 字段读取 | gateway + 桌面 | 待定：gateway 确认字段兼容，否则桌面要改 |
| 20 | `/api/user/*`（login、2fa、self、auth/refresh、auth/logout、register、topup…） | new-api | 固定应答 **404** JSON（`^~ /api/`，不会落到 SPA 200） | security E1 | web | 定（web 改接 `/api/v1/auth/*` 后不再调用） |
| 21 | `/api/oauth/*` | new-api | 固定应答 404 | 同上 | web | 定 |
| 22 | `/api/setup` | new-api | 固定应答 404 | security E1（高） | — | 定 |
| 23 | 管理分组 `/api/channel/*` `/api/token/*` `/api/log/*` `/api/option/*` `/api/user/:id`（admin）`/api/redemption/*` `/api/group/*` `/api/custom-oauth-provider/*` 等全部 new-api 管理接口 | new-api | 固定应答 404 | security E1 | — | 定 |
| 24 | 支付回调 `/api/user/epay/notify` `/api/subscription/epay/notify` `/api/stripe/webhook` `/api/creem/webhook` `/api/waffo/webhook` `/api/waffo-pancake/webhook/:env` | new-api | 固定应答 **503**（可重试，绝不 404） | security D7；现网 new-api 未配置任何支付渠道（options 无支付键，top_ups=0） | 所有者 | 待定：所有者确认没有支付渠道在用；有则按 D7 选方案 |
| 25 | `/v1/*`（models、messages、chat/completions、responses+WS、realtime、embeddings、images、audio…） | new-api relay → channel 1 → sub2api | sub2api（`limit_req fg_api`，600 s，WS 升级） | sub2api gateway 路由 | gateway + QA | 定（语义见 gateway 契约） |
| 26 | `/v1beta/*`（Gemini） | new-api relay | sub2api | 同上 | gateway | 定 |
| 27 | `/v1/dashboard/billing/*` `/dashboard/billing/*` | new-api（OpenAI 计费兼容） | 固定应答 404 | sub2api 无；security E1 | — | 定 |
| 28 | `/pg/chat/completions`（控制台 playground） | new-api | 固定应答 404 | sub2api 无 | web | 定 |
| 29 | `/mj/*` `/:mode/mj/*` | new-api | 固定应答 404 | sub2api 无 | — | 定 |
| 30 | `/console` | 跳转 302 → `/dashboard` | 跳转 302 → `/dashboard` | 不变 | — | 定 |
| 31 | `/console/topup` | 跳转 302 → `/wallet` | 跳转 302 → `/purchase` | sub2api 充值页是 `/purchase` | web | 待定：web 确认目标页 |
| 32 | `/console/*` | 跳转 302 → `/dashboard` | 跳转 302 → `/dashboard` | 不变 | — | 定 |
| 33 | `/wallet` `/purchase` `/plans` | `/wallet` new-api SPA；`/purchase` `/plans` 跳转 302 → `/wallet` | `/wallet` `/plans` 跳转 302 → `/purchase`；`/purchase` 前端 | sub2api 路由表 | web | 待定：web 确认 |
| 34 | `/usage-logs` `/usage-logs/*` | new-api SPA | 跳转 302 → `/usage` | sub2api 路由表 | web | 待定：web 确认 |
| 35 | `/dashboard` `/keys` `/profile` `/subscriptions` | new-api SPA | 前端（sub2api 同名页） | 同名但内容不同 | web | 定 |
| 36 | `/playground` `/chat/*` `/models` `/security` `/redemption-codes` `/system-settings/*` `/channels` `/users` 等 new-api 控制台页 | new-api SPA | `/playground` 跳转 302 → `/dashboard`；其余落到 sub2api SPA（未知路由由 SPA 处理） | sub2api 无同名页 | web | 待定：web 列出要保留跳转的深链 |
| 37 | `/terms` `/user-agreement` `/privacy-policy` | `/terms` 跳转 302 → `/user-agreement`（new-api 页） | 落到 sub2api SPA（`/legal/:documentId`） | sub2api 法律页路由不同 | web + 所有者 | **待定**：协议页由谁承载、地址是什么（登录协议勾选依赖它） |
| 38 | `/setup` 及 `/setup/*` | new-api SPA（已初始化） | 固定应答 404；`/setup/status` 保留给 SPA 启动探测（返回 `needs_setup:false`） | security E1 | gateway | 定 |
| 39 | `/health` | new-api SPA（无此接口） | sub2api `/health` | sub2api 健康检查 | — | 定 |
| 40 | `/assets/*` | new-api 前端资源 | sub2api 前端资源（catch-all） | — | — | 定 |
| 41 | 其他任意路径 | new-api（catch-all，HTML 200） | sub2api（catch-all，SPA） | — | — | 定 |
| 42 | `127.0.0.1:3000`（new-api 端口） | nginx `location /`、`@newapi`、公共 snippet 的上游 | **无任何 `proxy_pass` 指向**；容器停用且 `restart=no`，回滚窗口内保留 | security E1/E2；deploy-check 静态断言 | — | 定 |

## 2. sub2api.fluxgate.tech（管理域名，nginx 站点 `pool`）

| 路径 | 现网 | 切流后（`nginx/pool.hardened.conf`） | 状态 |
|---|---|---|---|
| `/` 全部 | 反代 sub2api 8080，无 IP 限制、无限流 | 反代 | 定 |
| `/api/v1/auth/*` | 无限流 | `limit_req fg_auth`（10 r/min，burst 10）；演练 25 次登录 25 次 429 | 定 |
| `/api/v1/admin/*` | 无限流 | `limit_req fg_admin`（5 r/s，burst 20） | 定 |
| `/v1/*` `/v1beta/*` | 开放（有效 key 即可调用模型） | 固定应答 404（new-api 走内部 docker 网络，不经此域名） | 待定：gateway 确认没有其他调用方走管理域名的 `/v1` |
| `/setup*` | `/setup/status` 匿名 200 | `/setup/status` 保留，其余 404 | 定 |
| `/register` | 页面可见，注册关闭 | 同左 | 定 |
| IP 白名单 | 无 | 预留 `include snippets/fluxgate-admin-allow.conf` | 待定：所有者决定 |

## 3. 与 web 盘点（22bdfb3）和 gateway routes.json（38e13c8）的逐条对照

**web 盘点里没有、但现网存在的路径（缺项）**：`/api/perf-metrics/summary`（现网 snippet 公开）；`/download/*` 与 `.exe` 附件；`/.well-known/acme-challenge/`；`/favicon.ico`；`/plaza/*` 的 CORS；`/rankings` `/about` 跳转；`/sign-in` `/sign-up`；`/forgot-password` `/reset` `/user/reset` `/otp`；`/oauth/*`（含 Google 回调 `/oauth/oidc`）；`/oauth/desktop/authorize`；`/api/v1/settings/public`（桌面，与 sub2api 同路径）；`/api/oauth/state`；`/api/setup`；六个支付回调；`/v1/*` `/v1beta/*` 模型接口；`/pg/*`；`/mj/*` `/:mode/mj/*`；`/dashboard/billing/*` `/v1/dashboard/billing/*`；`/playground` `/chat/*` 等控制台深链；`/user-agreement` `/privacy-policy`；`/setup`；`/assets/*`；nginx 往 SPA 注入的三个脚本（gate-v2.js v3、fg-nav.js v5、fg-auth.js v5）；管理域名整站。

**routes.json（38e13c8）与现网 nginx 不一致或过粗之处**：
1. 把 `/api/pricing` `/api/status` 和 `/api/user/*` 归在同一组。现网前两者走单独的正则 snippet（加 CORS *），后者走 catch-all。切流后的处置也不同：503 待契约，对比 404。
2. 没有列 `/api/perf-metrics/summary`、`/api/setup`、六个支付回调中的五个（`/api/user/epay/notify` 以外）、`/oauth/desktop/authorize`、`/oauth/*`、`/v1beta/*`、`/mj/*`、`/v1/dashboard/billing/*`、realtime/WS、全部管理分组、SPA 深链、nginx 跳转、`127.0.0.1:3000`。
3. 把 `/health`、`/api/v1/*`、`/v1/*` 归为「Sub2API admin/pool, not presently public fluxgate.tech owner」。但这些路径现网**已经在管理域名上公开**（`/v1/models` 401、`/api/v1/admin/*` 401、`/health` 200）。另外 `/api/v1/*` 在 fluxgate.tech 上现在由 new-api 承接（桌面 `/api/v1/desktop/*`、`/api/v1/settings/public`），是前缀重叠，不是空闲路径。
4. 把 `/` 列为「nginx static」是对的，但漏了 `sub_filter` 注入 gate-v2.js，切流后这一点要由 web 决定。
5. `"/v1/*"` 同时出现在 new-api relay 组和 Sub2API 组：现网 fluxgate.tech 的 `/v1/*` 只由 new-api 承接，管理域名的 `/v1/*` 才是 sub2api。

**标为待定、需要回答的问题**（分角色）：
- web：#1 首页是否继续注入 gate/fg-auth，以及改接 sub2api 后的 fg-auth；#8 #9 plaza 改用的新接口；#15 旧重置链接；#31 #33 #34 跳转目标；#36 要保留的控制台深链；#37 协议页地址。
- gateway：#8 #9 公开价格和状态接口的契约与路径；#16 OAuth 回调路径；#17 #18 桌面登录全部端点；#19 `/api/v1/settings/public` 字段兼容；管理域名 `/v1` 是否另有调用方。
- 所有者：#13 是否开放注册；#16 Google 控制台回调变更；#24 支付渠道确认；管理域名 IP 白名单。
