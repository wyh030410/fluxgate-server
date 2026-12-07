# Fluxgate / new-api 管理端运维检查清单

本清单针对仓库中固定的 new-api 版本。只在管理端操作，不改代码、不填写或记录真实密钥；完成每一项后用无痕窗口做一次用户侧验证。

## 1. 一键导入客户端（`Chats`）

1. 以管理员登录，进入系统设置中「客户端」或「Chats」配置项。
2. 保留 JSON 数组格式；该版本的设置名为 `Chats`，默认项包含 Cherry Studio、AionUI、流畅阅读、CC Switch、DeepChat、AQBot、Lobe Chat、AI as Workspace、AMA 问天和 OpenCat。
3. 至少保留 Cherry Studio：`{"Cherry Studio":"cherrystudio://providers/api-keys?v=1&data={cherryConfig}"}`。占位符由服务端在用户页面导入时填充，请不要手工替换成真实用户密钥。
4. 保存后，用普通用户创建一个临时令牌，在令牌页点击 Cherry Studio 导入，确认客户端收到站点地址和该令牌；然后撤销测试令牌。

## 2. 首页与公告

1. 在系统设置的站点内容区域设置 `HomePageContent`；此值由公开接口 `/api/home_page_content` 提供。
2. 在公告设置中填写 `Notice`；此值由 `/api/notice` 提供。公告写明维护时段、状态页链接和支持渠道，不放密钥、内部 IP 或上游名称。
3. 保存后分别以未登录状态访问上述两个公开接口，确认内容、编码和换行正确；再检查首页是否符合预期。

## 3. Uptime Kuma 状态页

1. 在独立的 Uptime Kuma 实例中创建 HTTP(s) Monitor，至少监控站点首页、`/api/status` 和一个无认证的健康检查路径；不要把真实 API Key 放入公开监控 URL。
2. 为每个监控设置合理超时、重试、通知渠道和维护窗口；将告警发到管理员而非用户群。
3. 创建公开 Status Page，只展示对用户有意义的服务名称和运行状态。
4. 将状态页 URL 写入 `Notice` 和首页内容。手动暂停一个测试监控，确认状态页和告警均会变化，再恢复。

## 4. Cloudflare Turnstile

1. 在 Cloudflare 为实际域名创建 Turnstile 小组件，选择合适的托管模式，复制站点密钥与私钥到密码管理器。
2. 在管理端「安全设置」填写 `TurnstileSiteKey`、`TurnstileSecretKey`，再开启 `TurnstileCheckEnabled`。该版本在启用时会校验站点密钥是否为空。
3. 在无痕窗口测试注册/登录流程，确认挑战可显示且失败时不能绕过。不要把私钥放入网页、公告或客户端配置。

## 5. 邮箱验证与 SMTP

1. 在系统设置填写 `SMTPServer`、`SMTPPort`、`SMTPAccount`、`SMTPToken`、`SMTPFrom`，按服务商启用 `SMTPSSLEnabled` 或 `SMTPStartTLSEnabled`。此版本还支持 `SMTPAccount` / `SMTPToken` 的 SMTP 鉴权检查。
2. 设置完成后先使用管理端的测试邮件功能（如界面提供），再从无痕窗口请求验证码。确认发件人、邮件到达和验证码有效期均正确。
3. 开启 `EmailVerificationEnabled`。该版本注册、重置密码等流程会据此要求验证码，并对请求实施限流。
4. 使用专用 SMTP 凭据和最小权限；不要使用个人邮箱主密码。

## 6. 第三方 OAuth 登录

1. 此固定版本直接提供 GitHub、LinuxDO、WeChat、Telegram 登录，以及 Discord、OIDC 和管理员配置的自定义 OAuth 提供方。Google 没有独立内置开关；如需 Google 登录，请通过 OIDC / 自定义 OAuth 配置，并以管理端当前显示的开关为准。
2. 在 OAuth 提供方后台登记回调地址。回调必须使用本站 HTTPS 域名，并与管理端显示的路径完全一致。
3. 在管理端填写对应 Client ID 与 Client Secret，开启相应登录项。GitHub 使用 `GitHubClientId` / `GitHubClientSecret`，LinuxDO 使用 `LinuxDOClientId` / `LinuxDOClientSecret`；启用检查会要求相应 Client ID 非空。OIDC（包括 Google OIDC）则填写 OIDC 设置中的 Client ID/Secret。
4. 每个提供方都用一名测试用户完整登录、退出、再次登录，并检查已有账号的绑定与解绑行为。关闭未测试或不需要的提供方。

## 发布前复核

- `Chats` 仍是合法 JSON，且测试令牌已撤销。
- `Notice` 与 `HomePageContent` 没有机密信息。
- Status Page 对外可访问，告警收件人正确。
- Turnstile、SMTP 与 OAuth 均在无痕窗口验证。
- 管理员账号启用强密码和二次验证（如部署中可用），并限制管理端访问来源。
