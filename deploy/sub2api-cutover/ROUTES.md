# 旧网址路由归属表（new-api → sub2api T 单网关）

> 2026-12-22：静态站一行（第 1–3 行）已被新官网取代，见 `docs/SITE-DEPLOY.md` 和 `deploy/sub2api/PLAN.md` §15。现在的路由以 `tools/deploy-check/cutover-urls.tsv` 为准。

- 现网列取自阶段 1 的只读核对（2026-12-21，`/etc/nginx/sites-enabled/{fluxgate,pool}` 与 `src/new-api/router/*.go`；生产镜像 new-api `usage-costs-843cd08-no11`，sub2api `0.2.26 / 9494105`，仓库源码 `src/sub2api` 也是 0.2.26（提交 `9494105`；只有 VERSION 文件写 0.2.25），见 [BASELINE.md](BASELINE.md) 版本四元组）。
- 「切流后」一列是候选配置 [`nginx/fluxgate-sub2api.conf`](nginx/fluxgate-sub2api.conf) 的行为，反代目标是新实例 T（`127.0.0.1:18090`，README §10）。**它记录的是候选，不是现网**。
- **47/47 只是「路由演练通过（契约未验）」**：隔离演练里 `tools/deploy-check/cutover-urls.tsv` 逐条断言了状态码、模式头和关键字，证明 nginx 把每个旧网址送到了表里写的承接方；它**不证明**承接方的接口契约、字段和功能等价。契约是否成立看下面的「契约待验」「联调缺口」和 §5 复验矩阵，单独出证据。
- 参照：web 盘点 `docs/SUB2API-WEB-CUTOVER-DEPENDENCIES.md` @ `22bdfb3`（PR #34 草稿）；gateway 路由表 `tools/sub2api-cutover/routes.json` @ `38e13c8`（PR #35）。两者都只读引用，未合入本分支。
- 承接类别：**静态** = nginx 静态文件；**跳转** = nginx `return 302`（写明目标）；**前端** = sub2api SPA 的前端路由；**sub2api** = 反代到 T 的接口；**固定应答** = nginx 直接返回（写明状态码）。
- 状态取值：**定**；**待定**（写明等谁）；**契约待验**（路径已定，接口契约未由 gateway 证明，最终迁移 SHA 上复验，§5）；**联调缺口**（sub2api 源码里没有对应实现或行为不同，§4）。
- 服务端桌面回调只接受 `http://127.0.0.1:<port>/callback`（`src/new-api/service/desktop_auth.go:147`）；客户端自己的自定义协议地址只在客户端里用，服务端从不把它作为回调地址，切换后服务器和 nginx 里也没有任何页面把登录结果交给它（security 2026-12-23 第 1 条）。

nginx 匹配顺序：`=` 精确 → 最长 `^~` 前缀 → 按文件顺序第一条正则 `~` → 最长普通前缀。现网没有 `rewrite`，只有 `return 302`。

## 1. fluxgate.tech

| # | 旧网址 / 前缀 | 现网承接（nginx 规则） | 切流后承接 | 依据 | 需要谁联调 | 状态 |
|---|---|---|---|---|---|---|
| 1 | `/` | 静态 `home.html`（`= /`，sub_filter 注入 gate-v2.js） | 静态 `home.html`，**不再注入** gate-v2.js | gate/fg-auth 基于 new-api 会话 cookie，和 sub2api 的 bearer 令牌不兼容；web 决定保留静态首页、停止注入，适配层由 web 负责 | web | 定（web 交付适配层） |
| 2 | `/models.html` `/docs.html` `/home.html` | 静态（`~ ^/(models\|home\|docs)\.html$`） | 静态 | 不变 | — | 定 |
| 3 | `/theme.css` `/theme.js` `/docs.js` `/brand/*` `/plaza/*` `/favicon.ico` `/logo.png` `/logo.svg` | 静态 | 静态 | 不变 | — | 定 |
| 4 | `/download/*`、`/downloads/*` | 静态（`.exe` 附件下载） | 固定应答 **404**（nginx 自己的 404，不管磁盘上有什么：不送出任何安装包、`SHA256SUMS.txt`、`latest.json`） | 业主 2026-12-23 砍掉客户端项目；QA 9.5，security 第 2、3 条 | — | 定（`download-check.sh`） |
| 4a | `/client/*` | 无 | 静态：`latest.json`、`SHA256SUMS.txt` 和 `Fluxgate-Setup-<x.y.z>-x64.exe`，由 `scripts/publish-client.sh` 放置；没发布时以及其他名字一律 **404** | 业主 2026-12-24 提供新客户端 | — | 定（`download-check.sh`） |
| 4b | `/status.json` | 无 | 静态：`/var/www/fluxgate/status.json`，由 `deploy/sub2api/ops/monitor.sh` 写入（`STATUS_FILE`），只有 `state` 和 `time`，`Cache-Control: no-store`；文件不存在时 **404** | 站外检查 `.github/workflows/uptime.yml` 读取 | — | 定 |
| 5 | `/.well-known/acme-challenge/` | 静态（certbot） | 静态 | 证书续期 | — | 定 |
| 6 | `/pricing` `/pricing/*` | 跳转 302 → `/models.html` | **404**，不跳转（QA 2026-12-22：旧 302 的绝对 Location 带出内部端口；另全部 server 块 `absolute_redirect off`） | 旧书签落到 404 | — | 定 |
| 7 | `/rankings` `/about` | 跳转 302 → `/` | 跳转 302 → `/` | 不变 | — | 定 |
| 8 | `/api/pricing` | new-api（正则 snippet，CORS *） | 固定应答 **503** `pending_contract`；公开路径保留（web） | sub2api 没有同形接口；plaza.js 依赖 new-api 的 pricing 格式 | gateway + web | **契约待验（阻塞，GATE_PUBLIC_PRICING）**：gateway 给出公开价格契约，须带逐模型 `pricing_config_status`；model-plaza 与现网等价**尚未证明**。§5 第 1 项 |
| 9 | `/api/status` | new-api（同上） | 固定应答 **503**；公开路径保留（web） | home/plaza/fg-auth 用它做品牌和开关 | gateway + web | **契约待验（阻塞）**：匿名状态接口契约。§5 第 2 项 |
| 10 | `/api/perf-metrics/summary` | new-api（同上） | 固定应答 **404**（`^~ /api/`） | PR #30 起 models.html 带 `no-perf`，不再调用；站点若重新启用须 gateway 给契约 | — | 定（可选调用，见 §4 第 6 项） |
| 11 | `/login` | new-api SPA | 前端（sub2api `/login`） | sub2api 路由表 | web | 定（页面样式归 web） |
| 12 | `/sign-in` | new-api SPA | 跳转 302 → `/login` | 同名页面在 sub2api 叫 login | web | 定 |
| 13 | `/register` | 跳转 302 → `/sign-up` | 前端（sub2api `/register`） | **现网 N-old 注册是开放的**：密码注册开、Google（OIDC）开、无邮箱验证、无 Turnstile、新用户额度 0（§6）。T 必须保持同样的注册行为 | gateway + 所有者 | 待定：T 上照现网开放并逐项对齐（GATE_WEB_AUTH）；所有者如要改变注册策略须单独决定 |
| 14 | `/sign-up` | new-api SPA | 跳转 302 → `/register` | 同上 | web | 定 |
| 15 | `/forgot-password` `/reset` `/user/reset` `/otp` | new-api SPA | `/forgot-password` → 前端（sub2api 同名页）；`/reset` `/user/reset` 落到 SPA，**等 gateway 的重置链接契约**；`/otp` 不是重置页（new-api 的二步验证页），不做重置跳转 | web 决定；邮件里的旧重置链接 | web + gateway | `/forgot-password` 定；`/reset` `/user/reset` **契约待验**（§5 第 5 项）；`/otp` 定（不跳转） |
| 16 | `/oauth/*`（含 `/oauth/oidc` Google 回调、`/oauth/:provider`） | new-api SPA/回调 | 跳转 302 → `/login` | 现网 Google 回调是 `https://fluxgate.tech/oauth/oidc`（14 天 15 次 200，§6）；sub2api 的回调是 `GET /api/v1/auth/oauth/{provider}/callback` | gateway + 所有者 | **契约待验（阻塞，GATE_OAUTH_CALLBACK）**：回调新增→并存→恢复的步骤见 README §4.4；§4 第 2 项、§5 第 6 项 |
| 17 | `/oauth/desktop/authorize` | new-api（服务端渲染授权页） | **200** 静态停用提示页「此版本已停用，请到 fluxgate.tech 网页注册并领取 key 使用」（`compat/desktop-upgrade.html`，自带 CSP，任意查询串，不跳转、不代理，没有脚本和令牌）；**临时**，切换日 + 30 天与 `/api/v1/desktop/token` 401 一起删除（`deploy/sub2api/PLAN.md` §16） | sub2api 没有桌面授权；旧客户端只需看到停用提示 | release | 定（`tools/deploy-check/compat-check.sh`） |
| 18 | `/api/v1/desktop/*`（14 个接口，§5 第 4 项逐个列出） | new-api（`/api` 下） | 固定应答 **503** `pending_contract` | 同上；与 sub2api 的 `/api/v1/*` 前缀重叠，候选用更长的 `^~ /api/v1/desktop/` 单独截住 | gateway + 桌面 | **联调缺口（阻塞，GATE_DESKTOP）**：同上 |
| 19 | `/api/v1/settings/public` | new-api（桌面公开设置：`{success, data:{support_contacts:[...]}}`） | sub2api（同路径，sub2api 自己的匿名设置） | **同路径不同语义**：QA 实测 sub2api 的应答缺旧的 `success` 和 `data.support_contacts` | gateway + 桌面 | **契约待验 / 联调缺口**：§4 第 3 项、§5 第 7 项 |
| 20 | `/api/user/*`（login、2fa、self、auth/refresh、auth/logout、register、topup…） | new-api | 固定应答 **404** JSON（`^~ /api/`，不会落到 SPA 200） | security E1 | web | 定（web 改接 `/api/v1/auth/*` 后不再调用） |
| 21 | `/api/oauth/*` | new-api | 固定应答 404 | 同上 | web | 定 |
| 22 | `/api/setup` | new-api | 固定应答 404 | security E1（高） | — | 定 |
| 23 | 管理分组 `/api/channel/*` `/api/token/*` `/api/log/*` `/api/option/*` `/api/user/:id`（admin）`/api/redemption/*` `/api/group/*` `/api/custom-oauth-provider/*` 等全部 new-api 管理接口 | new-api | 固定应答 404 | security E1 | — | 定 |
| 24 | 支付回调 `/api/user/epay/notify` `/api/subscription/epay/notify` `/api/stripe/webhook` `/api/creem/webhook` `/api/waffo/webhook` `/api/waffo-pancake/webhook/:env` | new-api | 固定应答 **503**（可重试，绝不 404） | security D7；只读核对：现网没有任何支付配置键，订单、订阅、兑换、预扣全部为 0，六个回调 14 天 0 次命中（§6） | 所有者 | 待定：所有者确认外部支付平台后台没有指向这些地址的配置（外部无法核对） |
| 25 | `/v1/*`（models、messages、chat/completions、responses+WS、realtime、embeddings、images、audio…） | new-api relay → channel 1 → S-old | T（`limit_req fg_api`，600 s，WS 升级） | sub2api gateway 路由 | gateway + QA | 定（语义见 gateway 契约） |
| 26 | `/v1beta/*`（Gemini） | new-api relay | T | 同上 | gateway | 定 |
| 27 | `/v1/dashboard/billing/*` `/dashboard/billing/*` | new-api（OpenAI 计费兼容） | 固定应答 404 | sub2api 无；security E1 | — | 定 |
| 28 | `/pg/chat/completions`（控制台 playground） | new-api | 固定应答 404 | sub2api 无 | web | 定 |
| 29 | `/mj/*` `/:mode/mj/*` | new-api | 固定应答 404 | sub2api 无 | — | 定 |
| 30 | `/console` | 跳转 302 → `/dashboard` | 跳转 302 → `/dashboard` | 不变 | — | 定 |
| 31 | `/console/topup` | 跳转 302 → `/wallet` | 跳转 302 → `/purchase` | 候选映射（web）：sub2api 充值页是 `/purchase` | web | **候选**：必须功能等价（能看到余额并完成充值或明确提示），由 web 验收 |
| 32 | `/console/*` | 跳转 302 → `/dashboard` | 跳转 302 → `/dashboard` | 不变 | — | 定 |
| 33 | `/wallet` `/purchase` `/plans` | `/wallet` new-api SPA；`/purchase` `/plans` 跳转 302 → `/wallet` | `/wallet` `/plans` 跳转 302 → `/purchase`；`/purchase` 前端 | 候选映射（web） | web | **候选**：同上，功能等价由 web 验收 |
| 34 | `/usage-logs` `/usage-logs/*` | new-api SPA | 跳转 302 → `/usage` | 候选映射（web） | web | **候选**：功能等价（同一用户能看到同样的用量记录，含导入的历史）由 web 验收 |
| 35 | `/dashboard` `/keys` `/profile` `/subscriptions` | new-api SPA | 前端（sub2api 同名页） | 同名但内容不同 | web | 定 |
| 36 | `/playground` `/chat/*` `/models` `/security` `/redemption-codes` `/system-settings/*` `/channels` `/users` 等 new-api 控制台页 | new-api SPA | 入口保留；`/playground` → `/dashboard` 是**过渡**跳转；其余落到 sub2api SPA | web：落到 SPA 的未知页面**不算成功** | web | 待定：web 给出每个深链的去向，未给出前不计为通过 |
| 37 | `/terms` `/user-agreement` `/privacy-policy` | `/terms` 跳转 302 → `/user-agreement`（new-api 页） | 三个地址保留；目标 `/legal/:documentId` 在所有者确认后再接 | 现网两页是空壳（接口返回空串，§6）；登录协议勾选依赖它 | web + 所有者 | **待定**：所有者确认法律文本和责任主体，web 给出 documentId 后接跳转 |
| 38 | `/setup` 及 `/setup/*` | new-api SPA（已初始化） | 固定应答 404；`/setup/status` 保留给 SPA 启动探测（返回 `needs_setup:false`） | security E1 | gateway | 定 |
| 39 | `/health` | new-api SPA（无此接口） | T `/health` | sub2api 健康检查 | — | 定 |
| 40 | `/assets/*` | new-api 前端资源 | T 前端资源（catch-all） | — | — | 定 |
| 41 | 其他任意路径 | new-api（catch-all，HTML 200） | T（catch-all，SPA） | — | — | 定 |
| 42 | `127.0.0.1:3000`（new-api 端口） | nginx `location /`、`@newapi`、公共 snippet 的上游 | **无任何 `proxy_pass` 指向**；容器停用且 `restart=no`，回滚窗口内保留 | security E1/E2；deploy-check 静态断言 | — | 定 |

## 2. sub2api.fluxgate.tech（管理域名，nginx 站点 `pool`）

**2026-12-28 起按所有者的决定对外开放**：管理员用密码加手机验证码（`totp_enabled`）登录，在任何地方都能充值；`/` 转到 `/admin/users`。要关回去：在 `nginx/pool.hardened.conf` 的 443 server 里加回 `return 403;`。在 fluxgate.tech 用 Google 登录不会问手机验证码，所以管理员的 Google 账号自己要开两步验证。

切流前反代 S-old（`127.0.0.1:8080`）；切流后（`nginx/pool.hardened.conf`）反代 **T**（`127.0.0.1:18090`，security G7），S-old 停用（`restart=no`，保留到回滚窗口结束）。

| 路径 | 现网（S-old） | 切流后（T） | 状态 |
|---|---|---|---|
| 写法 | 全站反代 S-old，无 IP 限制、无限流 | **路径白名单**（安全 M1）：只有下面列出的路径转给 T，其余一律 404 | 定 |
| `/api/v1/auth/*` | 无限流 | `limit_req fg_auth`（10 r/min，burst 10）；演练 25 次登录出现 429 | 定 |
| `/api/v1/admin/*` | 无限流 | `limit_req fg_admin`（5 r/s，burst 20）；带 `x-api-key` 的请求 403，只认登录 | 定 |
| `/api/v1/auth/oauth/*`、`/api/v1/auth/register`、`/api/v1/auth/send-verify-code` | 开放 | 不在这里登录 Google（302 到 `/login`）、不注册（404） | 定 |
| `/api/v1/` 其余 | 无限流 | `limit_req fg_api`（20 r/s，burst 40） | 定 |
| `/health`、`/assets/*`、根目录静态文件（`*.svg` `*.ico` `*.png` 等） | 反代 | 反代 T | 定 |
| SPA 客户端路由（`/`、`/login`、`/admin/*`、`/dashboard`、`/keys`、`/usage`、`/auth/*` 等 27 个首段，取自 `frontend/src/router`） | 反代 | 转给 T 时路径改写成 `/`（不带参数），T 只返回 SPA 首页 | 定：deploy-check 从源码核对，换版本要复验（§5 第 10 项） |
| `/v1/*` `/v1beta/*` | 开放（有效 key 即可调用模型） | 404 | 定：调用方核对见下 |
| 根路径模型接口：`/responses` `/chat/completions` `/messages/count_tokens` `/models` `/embeddings` `/images/*` `/videos/*` `/realtime` `/tts` `/stt` `/web_search` `/x_search` `/alpha/search` `/custom-voices` `/contents/generations/tasks` `/v3/*` `/api/v3/*` `/backend-api/codex/*` `/antigravity/*` `/.well-known/oauth-*` | 开放（S-old 0.2.26 注册在根路径，无限流） | 404（不在白名单里） | 定：14 天只读核对 0 次成功调用，见下 |
| 其余任何路径（扫描路径等） | SPA 兜底 200 | 404 | 定 |
| `/setup*` | `/setup/status` 匿名 200 | `/setup/status` 保留，其余 404 | 定 |
| `/register` | 页面可见，注册关闭 | 同左 | 定 |
| IP 白名单 | 无 | 预留 `include snippets/fluxgate-admin-allow.conf`，样例 [`nginx/fluxgate-admin-allow.conf.example`](nginx/fluxgate-admin-allow.conf.example)；后门是 SSH 隧道 `ssh -N -L 18090:127.0.0.1:18090 fluxgate` 直连 T（不经 nginx，白名单配错也能进） | 待定：所有者确认固定出口 IP 后启用 |

**管理域名调用方核对**（只读，S-old 日志 2026-12-08T08:11Z → 2026-12-21T12:31Z，nginx 日志 2026-12-07 → 12-21；报告 `reports/admin-callers-*.txt`，不含 IP 明文）：
- 成功的 `/v1` 调用**全部**来自 new-api 的内部 docker 地址（经 channel 1，不走域名）：`POST /v1/messages` 485 次、`GET /v1/models` 2 次。经管理域名从外部来的 `/v1` 只有 7 次，全部 4xx（4 个 IP，5 次浏览器、2 次 curl）；主机本地 3 次 4xx。结论：管理域名的 `/v1` 关闭后没有已知调用方受影响。
- **根路径模型接口**（安全 M1，只读，2026-12-07 → 12-21 nginx 访问日志 14 份轮转 + S-old 自 2026-12-08 起的 http.access 日志 + S-old `usage_logs` 按 `inbound_endpoint` 汇总；报告 `reports/m1-root-paths-summary.md`，只有汇总）：S-old 14 天 485 条用量全部是 `/v1/messages`，根路径 0 条。nginx 在这些路径族上的 43 次 2xx 全部是扫描器探测（`/v3/.env`、`/live/.env`、`/images/.../cache.php`、`/models/metadata`、`/v3/api-docs` 等），拿到的是约 1 KB 的 SPA 兜底页，不是模型响应。其余是 404/301/429。结论：没有调用方，直接 404，不需要所有者决定。
- `/api/v1/auth/*` 1985 次浏览器（1 个 IP）+ 2 次 curl；`/api/v1/admin/*` 185 次浏览器（同 1 个 IP）+ 1 次 curl；`/admin*` 页面 24 次浏览器（4 个 IP）+ 2 次 curl。运维入口实际只有一个稳定出口 IP，适合做白名单，但是否固定需所有者确认。

## 3. 与 web 盘点（22bdfb3）和 gateway routes.json（38e13c8）的逐条对照

**web 盘点里没有、但现网存在的路径（缺项）**：`/api/perf-metrics/summary`（现网 snippet 公开）；`/download/*` 与 `.exe` 附件；`/.well-known/acme-challenge/`；`/favicon.ico`；`/plaza/*` 的 CORS；`/rankings` `/about` 跳转；`/sign-in` `/sign-up`；`/forgot-password` `/reset` `/user/reset` `/otp`；`/oauth/*`（含 Google 回调 `/oauth/oidc`）；`/oauth/desktop/authorize`；`/api/v1/settings/public`（桌面，与 sub2api 同路径）；`/api/oauth/state`；`/api/setup`；六个支付回调；`/v1/*` `/v1beta/*` 模型接口；`/pg/*`；`/mj/*` `/:mode/mj/*`；`/dashboard/billing/*` `/v1/dashboard/billing/*`；`/playground` `/chat/*` 等控制台深链；`/user-agreement` `/privacy-policy`；`/setup`；`/assets/*`；nginx 往 SPA 注入的三个脚本（gate-v2.js v3、fg-nav.js v5、fg-auth.js v5）；管理域名整站。

**routes.json（38e13c8）与现网 nginx 不一致或过粗之处**：
1. 把 `/api/pricing` `/api/status` 和 `/api/user/*` 归在同一组。现网前两者走单独的正则 snippet（加 CORS *），后者走 catch-all。切流后的处置也不同：503 待契约，对比 404。
2. 没有列 `/api/perf-metrics/summary`、`/api/setup`、六个支付回调中的五个（`/api/user/epay/notify` 以外）、`/oauth/desktop/authorize`、`/oauth/*`、`/v1beta/*`、`/mj/*`、`/v1/dashboard/billing/*`、realtime/WS、全部管理分组、SPA 深链、nginx 跳转、`127.0.0.1:3000`。
3. 把 `/health`、`/api/v1/*`、`/v1/*` 归为「Sub2API admin/pool, not presently public fluxgate.tech owner」。但这些路径现网**已经在管理域名上公开**（`/v1/models` 401、`/api/v1/admin/*` 401、`/health` 200）。另外 `/api/v1/*` 在 fluxgate.tech 上现在由 new-api 承接（桌面 `/api/v1/desktop/*`、`/api/v1/settings/public`），是前缀重叠，不是空闲路径。
4. 把 `/` 列为「nginx static」是对的，但漏了 `sub_filter` 注入 gate-v2.js；web 已决定切流后停止注入（#1）。
5. `"/v1/*"` 同时出现在 new-api relay 组和 Sub2API 组：现网 fluxgate.tech 的 `/v1/*` 只由 new-api 承接，管理域名的 `/v1/*` 才是 sub2api。

## 4. 联调缺口（gateway 源码对照，@ `0d126be`）

依据：sub2api 认证路由 [`src/sub2api/backend/internal/server/routes/auth.go#L83-L220`](https://github.com/wyh030410/fluxgate-server/blob/0d126be/src/sub2api/backend/internal/server/routes/auth.go#L83-L220)；本表 [`ROUTES.md#L19-L48`](https://github.com/wyh030410/fluxgate-server/blob/0d126be/deploy/sub2api-cutover/ROUTES.md#L19-L48)（0d126be 时的 #1–#30）。

| # | 缺口 | 旧行为（new-api） | sub2api 现状 | 谁补 | 闸门 |
|---|---|---|---|---|---|
| 1 | 桌面接口 | `/oauth/desktop/authorize` + 14 个 `/api/v1/desktop/*`（token、me、revoke、studio、usage、keys、workbench） | 源码无对应路由；候选 nginx 返回 503 | gateway + 桌面 | GATE_DESKTOP |
| 2 | OAuth 回调 | Google 回调 `/oauth/oidc`（服务端地址 `https://fluxgate.tech`） | `GET /api/v1/auth/oauth/{github\|google\|linuxdo\|wechat\|oidc\|dingtalk}/callback`；路径和参数不同，需在 Google 控制台新增回调 | gateway + 所有者 | GATE_OAUTH_CALLBACK |
| 3 | `/api/v1/settings/public`（#19） | `{success:true, data:{support_contacts:[...]}}` | 同路径返回 sub2api 自己的公开设置，缺 `success` 和 `data.support_contacts` | gateway（或桌面改读法） | GATE_DESKTOP |
| 4 | `/api/pricing`（#8） | new-api 价格表（`success`、`data`、`vendors`、`group_ratio`、`usable_group`、`supported_endpoint`、`auto_groups`、`model_order`） | 无同形接口；gateway 要求逐模型带 `pricing_config_status` | gateway + web | GATE_PUBLIC_PRICING |
| 5 | `/api/status`（#9） | 匿名状态（品牌、开关） | 无同形接口 | gateway + web | GATE_PUBLIC_PRICING |
| 6 | `/api/perf-metrics/summary`（#10，可选） | 公开性能摘要 | 无；PR #30 起站点不调用，若重新启用须给契约 | gateway | — |

## 5. 最终迁移 SHA 复验矩阵

QA 用 PR41 `0d126be` + PR35 `6abc030` 实测的当前结果（2026-12-21）。在 gateway 交付的**最终迁移 SHA** 上逐项复验，全部通过前对应闸门保持 `open`，`cutover.sh preflight` 拒绝执行。导入（GATE_IMPORTER）和反向追平（GATE_REVERSE_TOOL）两道闸门在隔离演练拿到证据前同样保持阻塞。

| # | 项 | 旧契约（new-api） | 当前结果 | 复验方法（最终 SHA） |
|---|---|---|---|---|
| 1 | `GET /api/pricing` | 200，CORS `*`，JSON 字段见 §4 第 4 项 | 经 nginx 503 `pending_contract`；直连 T 404 | 部署最终 SHA 到隔离演练，经 nginx 与直连各请求一次，比对 gateway 契约字段（含逐模型 `pricing_config_status`），plaza 页渲染与现网等价 |
| 2 | `GET /api/status` | 200，CORS `*`，匿名品牌与开关 | 经 nginx 503；直连 404 | 同上，比对 home/plaza/fg-auth 读取的每个字段 |
| 3 | `GET /oauth/desktop/authorize` | 200 服务端授权页；非法 `redirect_uri`/`client_id` 400 | 经 nginx 503；直连 404 | 按 `src/new-api/router/desktop_login_test.go` 的用例（合法 PKCE、非法回调、非法 client）逐条请求 |
| 4 | 14 个 `/api/v1/desktop/*`：`POST authorize` `POST token` `POST workbench/keys/revoke` `GET me` `POST revoke` `GET studio/catalog` `GET studio/overview` `GET usage/summary` `GET usage/trend` `GET usage/models` `GET usage/logs` `POST keys/ensure` `POST workbench/keys` `POST workbench/keys/renew` | 见 `src/new-api/router/access_token_scope_test.go:77-91` 与 `desktop_login_test.go`（令牌轮换、撤销、限流桶、body 上限） | 经 nginx 503；直连 404 | 用桌面客户端或同一组用例对 14 个接口逐个复验：成功形状、401/429/400 分支、令牌轮换后旧令牌失效 |
| 5 | `/reset` `/user/reset`（旧重置链接） | new-api SPA 重置页 | 落到 sub2api SPA（未知页，不算通过） | gateway 给出重置链接契约后，用一封旧格式重置邮件的链接端到端走通 |
| 6 | Google OAuth 回调 | `https://fluxgate.tech/oauth/oidc` | 候选 `/oauth/*` 302 → `/login`；T 回调 `/api/v1/auth/oauth/oidc/callback`（契约未验） | 演练：控制台新增 T 回调 → 新旧并存期间两边各登录一次 → 回滚后旧回调仍可用（README §4.4） |
| 7 | `GET /api/v1/settings/public` | `{success:true, data:{support_contacts:[...]}}` | 经 nginx 到 T：200，但缺 `success` 与 `data.support_contacts` | 经 nginx 请求，断言两个字段存在且 `support_contacts` 与现网 `DESKTOP_PUBLIC_SETTINGS` 一致 |
| 8 | 导入（G1/G2） | — | 演练用替身 `drill/fake-import.sh` 通过对账（REHEARSAL.md） | gateway 交付正式导入命令后替换 `PIN_IMPORTER_PATH`，在隔离演练重跑 H1/R/G2b，对账全过后关闭 GATE_IMPORTER |
| 9 | 反向追平（G6） | — | 正式工具未交付；`rollback.sh` 的后半段（冻结 T → 工具 → 逐用户对账 → 新基线 → 回滚）已接好，演练 E2 用替身 `drill/fake-reverse.sh` 跑通；没有钉住工具时仍以退出码 3 拒绝（演练 E） | 用正式工具替换 `PIN_REVERSE_TOOL_PATH`/`SHA256`，在隔离演练重跑 E、E2，逐用户对账全过后再关闭 GATE_REVERSE_TOOL |
| 10 | 根路径模型接口与 SPA 路由（M1） | — | 0.2.26：fluxgate.tech 用 `fluxgate-sub2api-rootapi.conf` 关闭；管理域名白名单；deploy-check 从源码核对 | 最终 SHA 的 `routes/gateway.go`、`routes/mcp.go`、`frontend/src/router` 有新增时 deploy-check 会失败：按新路由更新 rootapi 和白名单，重跑演练 C |

## 6. 只读核对结论（与上表相关）

- **注册**（N-old，代码默认值，数据库无覆盖）：开放注册、密码注册开、邮箱验证关、Turnstile 关、GitHub 关、OIDC（Google）开、新用户额度 0。用户 29 个，全部创建于 2026-12-08 → 12-21；28 个仅密码，1 个 OIDC。T 必须保持同样行为（GATE_WEB_AUTH）。
- **支付**：options 无任何支付键；top_ups、subscription_orders、subscription_plans、user_subscriptions、redemptions、预扣全部为 0；六个回调 14 天 0 次命中。外部支付平台后台的回调配置无法从主机核对，需所有者确认。
- **Google OAuth**：回调 `https://fluxgate.tech/oauth/oidc`（ServerAddress），14 天命中 `/oauth/oidc` 15 次（200）、`/api/oauth/oidc` 5 次、`/api/oauth/state` 29 次。控制台由所有者维护。
- **协议页**：`/user-agreement` `/privacy-policy` 的接口返回空串，页面是空壳。
- 报告目录 `F:\fluxgate-build-tmp\cutover-95\reports\`（不入库）：`newapi-reg-pay-ro.txt`、`callbacks-oauth-ro.txt`、`admin-callers-*.txt`、`legal/`。
