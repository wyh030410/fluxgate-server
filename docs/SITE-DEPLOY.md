# 公开站部署说明

公开站在 `site/`，构建成静态文件，和 sub2api 放在同一个域名下。页面直接请求同源的 `/api/v1` 和 `/v1`，登录、密钥、使用记录都用 sub2api 自带的控制台。旧的 `web/` 目录和 React 预览（`/preview/`）已经删除。

本文列出的 nginx、部署脚本和文档改动都没有包含在公开站的 PR 里，需要负责部署的人完成。

## 构建和产物

```sh
cd site
npm ci
npm run typecheck && npm test && npm run build    # Node 24+
```

产物在 `site/dist/`，不进 git：

| 产物 | 线上地址 | 建议缓存 |
| --- | --- | --- |
| `home.html` | `/` 和 `/home.html` | `no-cache` |
| `models.html`、`docs.html`、`playground.html` | 同名路径 | `no-cache` |
| `desktop-connect/index.html` | `/desktop-connect/` | `no-store` |
| `site/*` | `/site/*`，文件名带内容哈希 | `public, max-age=31536000, immutable` |
| `brand/*` | `/brand/*` | 1 天，和现在一样 |

上传到 `/var/www/fluxgate/` 时，先传 `site/` 和 `brand/`，再传 HTML。旧的 `site/` 文件先保留，这样已经打开的页面和回滚都不受影响。不要动 `/var/www/fluxgate/download/`。

回滚：重新构建上一个版本并上传。

## nginx

公开站需要的路径（改 `deploy/sub2api-cutover/nginx/fluxgate-static.conf`）：

| 路径 | 处理 |
| --- | --- |
| `= /` | 返回 `home.html`（现有配置已经是这样） |
| `/home.html`、`/models.html`、`/docs.html` | 静态文件（已有） |
| `/playground.html` | 静态文件，**新增** |
| `/site/` | 静态文件，**新增**。缺了它所有页面都是空白 |
| `/desktop-connect/` | 静态文件，**新增**，需要单独的响应头和日志设置，见[下文](#连接桌面端desktop-connect) |
| `/brand/`、`/favicon.ico`、`/download/` | 静态文件（已有） |
| `/api/v1/`、`/v1/` | 转发给 sub2api（已有）。`/v1/chat/completions` 要关闭响应缓冲，操练场才能逐字显示 |
| `/login`、`/register`、`/dashboard`、`/keys`、`/usage`、`/profile`、`/assets/` | 转发给 sub2api（已有） |

```nginx
location ~ ^/(models|home|docs|playground)\.html$ {
    root /var/www/fluxgate;
    add_header Cache-Control "no-cache" always;
}
location ^~ /site/ {
    root /var/www/fluxgate;
    add_header Cache-Control "public, max-age=31536000, immutable";
}
```

静态资源用 `/site/` 而不用 `/assets/`，因为 `/assets/` 属于 sub2api 控制台。

可以删除：`/plaza/`，`/theme.css`、`/theme.js`、`/docs.js`，`deploy/nginx/fluxgate` 里注入 `gate-v2.js`、`fg-nav.js`、`fg-auth.js` 的 `sub_filter`，以及 `deploy/nginx/fluxgate-public-react-preview.conf`。新站不请求 `/api/pricing` 和 `/api/status`。

## sub2api 后台配置

1. 模型广场：`model_plaza_enabled` 打开，`model_plaza_require_auth` 保持关闭，并配好分组、渠道和模型。没打开时接口返回 404，页面显示「模型广场暂未开放」。没有模型的分组不会出现在接口里。
2. Google 登录：回调地址填 `https://fluxgate.tech/api/v1/auth/oauth/google/callback`。
3. 站名和 logo：站名填 `Fluxgate`（默认是 `Sub2API`），logo 填 `https://fluxgate.tech/brand/logo.svg?v=2`。这两项只影响控制台，公开站的站名和 logo 是固定的。
4. 联系方式 `contact_info`：填了会显示在公开站页脚，留空则不显示。
5. 协议文档 `login_agreement_documents` 不用配置，公开站不显示协议链接。

### 充值

上线时不开在线支付。公开站的「充值」只弹出联系开发者的提示，不链接到 `/purchase`。

sub2api 控制台的 `payment_enabled` 默认是关闭的，保持关闭即可，不用改代码：

- 侧栏的「充值/订阅」和「我的订单」自动隐藏（`AppSidebar.vue` 用 `payment_enabled` 控制）。
- 直接打开 `/purchase` 会跳到 `/dashboard`（`router/index.ts` 的 `requiresPayment` 检查）。
- 「我的订阅」页里，有订阅的用户会看到「续费」按钮，点了也会跳到 `/dashboard`。不卖订阅时把 `subscription_enabled` 关掉，这个入口就一起隐藏。它默认是打开的。
- 余额不足提醒邮件里的充值链接 `balance_low_notify_recharge_url` 不要填 `/purchase`。留空时后台保存会自动填成站点首页。

公开站设置读取失败时，控制台会按「已开启」处理，短暂显示充值入口。这是上游的行为，恢复后自动消失。

## 连接桌面端（`/desktop-connect/`）

用户在控制台里点这个页面的按钮，把自己的个人 API 密钥交给本机的桌面客户端。sub2api 会把**登录令牌放在这个页面的地址参数里**，所以下面的日志和响应头设置是必需的。

产物是 `site/dist/desktop-connect/index.html`，上传到 `/var/www/fluxgate/desktop-connect/`。它的脚本和样式也在 `/site/` 下。

```nginx
location ^~ /desktop-connect/ {
    root /var/www/fluxgate;
    index index.html;
    access_log off;
    error_log /dev/null;    # error_log 会写出完整请求行，包括令牌
    add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; form-action http://127.0.0.1:*; frame-ancestors 'self'; base-uri 'none'" always;
    add_header Referrer-Policy "origin" always;
    add_header Cache-Control "no-store" always;
    add_header X-Content-Type-Options "nosniff" always;
}
```

- 不要给这个路径加 `X-Frame-Options: DENY`。允许同源嵌入由 `frame-ancestors 'self'` 负责。
- `Referrer-Policy` 必须是 `origin`。用 `no-referrer` 或 `strict-origin` 时，浏览器在表单里发送 `Origin: null`，桌面客户端会拒绝。
- 不要对这个路径限流。域名前面如果还有 CDN 或负载均衡，它们的访问日志同样不能记录这个路径的参数。
- 建议把 `jwt.access_token_expire_minutes` 设为 15 到 60。默认是 0，此时登录令牌 24 小时有效。

sub2api 后台：

1. 建一个名字正好是 `fluxgate-anthropic` 的分组，平台选 Anthropic，不勾选「仅限 Claude Code」，并且用户可以使用。不要给它填其他语言的名称，因为接口会按浏览器语言返回译名，页面就找不到它。
2. 在「自定义菜单」加一项，可见范围选「用户」，地址填完整的 `https://fluxgate.tech/desktop-connect/`，并隐藏「在新标签页打开」按钮（`hide_open_button`），那个按钮的链接里也带令牌。名称可以自定，客户端按地址找这一项。

检查：登录后从侧栏打开这一项，页面显示「请从桌面客户端发起连接」；`access.log` 和 `error.log` 里搜不到 `token=`。

## 仓库里还引用旧站的地方

| 位置 | 需要的改动 |
| --- | --- |
| `deploy/nginx/fluxgate`、`deploy/nginx/fluxgate-public.conf`、`deploy/nginx/fluxgate-public-react-preview.conf` | 见上面的 nginx 一节 |
| `deploy/sub2api-cutover/nginx/fluxgate-static.conf` | 见上面的 nginx 一节 |
| `tools/deploy-check/cutover-urls.tsv` | `/plaza/official.json` 和 `/brand/fg-nav.js` 不再存在；`/models.html` 里不再有 `model-plaza` 字样，改为检查 `Fluxgate`；新增 `/playground.html` 和一个 `/site/` 文件 |
| `deploy/sub2api-cutover/README.md`、`ROUTES.md`、`BASELINE.md`、`PINS.env.example`、`baseline/live-files.sha256` | 旧站文件的路径和校验值 |
| `docs/RELEASE.md` | 静态站一行改为 `site/`；客户端版本号现在在 `site/src/lib/links.ts`；回滚步骤见本文 |
| `docs/DESKTOP-LOGIN.md`、`src/new-api/` 里的注释 | 随旧系统一起处理 |

## 上线后检查

- `/`、`/models.html`、`/docs.html`、`/playground.html` 返回 200，浏览器控制台没有报错。
- 未登录时模型广场能看到价格，并和后台配置的价格核对至少一个模型。
- 在 `/login` 登录后回到首页，右上角显示账号和余额。
- 操练场用自己的密钥发一条消息，回复逐字出现，`/usage` 里有对应记录。
