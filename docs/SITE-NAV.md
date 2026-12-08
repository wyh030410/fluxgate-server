# Fluxgate site navigation

All top-bar links are ordinary full-page links. Protected destinations are intercepted for guests by `fg-auth.js` and show the sign-in modal with its five-second countdown.

| Surface / link | Guest behavior | Signed-in behavior |
| --- | --- | --- |
| Header: 首页 | Opens `/` | Opens `/` |
| Header: 模型广场 | Opens `/models.html` | Opens `/models.html` |
| Header: 文档 | Opens `/docs.html` | Opens `/docs.html` |
| Header: 下载客户端 | Opens `/#download` | Opens `/#download` |
| Header: 控制台 | Sign-in gate, then `/dashboard` | Opens `/dashboard` |
| Header: 登录 | Opens the sign-in modal | Replaced by avatar menu |
| Header: 注册 | Opens `/sign-up` | Replaced by avatar menu |
| Avatar menu: 控制台 | Not shown | Opens `/dashboard` |
| Avatar menu: 钱包 | Not shown | Opens `/wallet` |
| Avatar menu: 个人设置 | Not shown | Opens `/profile` |
| Avatar menu: 退出登录 | Not shown | Logs out; SPA returns to `/`, static pages update in place |
| Home: Windows download CTAs | Downloads `/download/Fluxgate-Setup-latest-x64.exe` | Same download |
| Home: API/documentation CTA | Opens `/docs.html` | Opens `/docs.html` |
| Home: registration CTAs | Opens `/sign-up` | Opens `/sign-up` |
| Docs: create-key links | Sign-in gate, then `/keys` | Opens `/keys` |
| Models: API documentation | Opens `/docs.html` | Opens `/docs.html` |
| Models: 创建 API 密钥 | Sign-in gate, then `/keys` | Opens `/keys` |

## nginx compatibility redirects

| Incoming path | 302 destination |
| --- | --- |
| `/pricing`, `/pricing/...` | `/models.html` |
| `/rankings`, `/about` | `/` |
| `/console`, `/console/...` | `/dashboard` (except `/console/topup`) |
| `/console/topup` | `/wallet` |
| `/register` | `/sign-up` |
| `/purchase`, `/plans` | `/wallet` |
| `/terms` | `/user-agreement` |

## new-api operator settings

Set `HeaderNavModules` to:

```json
{"home":false,"console":true,"pricing":{"enabled":true,"requireAuth":false},"rankings":{"enabled":false,"requireAuth":false},"docs":false,"about":false}
```

Set `SidebarModulesAdmin` to the default value, with `chat.chat=false`, `console.midjourney=false`, and `console.task=false`.

Set `general_setting.docs_link` to `https://fluxgate.tech/docs.html`.
