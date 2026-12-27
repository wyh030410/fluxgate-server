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
| `models.html`、`docs.html`、`playground.html`、`connect.html` | 同名路径 | `no-cache` |
| `site/*` | `/site/*`，文件名带内容哈希 | `public, max-age=31536000, immutable` |
| `brand/*` | `/brand/*` | 1 天，和现在一样 |

上传到 `/var/www/fluxgate/` 时，先传 `site/` 和 `brand/`，再传 HTML。旧的 `site/` 文件先保留，这样已经打开的页面和回滚都不受影响。

回滚：重新构建上一个版本并上传。

## nginx

公开站需要的路径（改 `deploy/sub2api-cutover/nginx/fluxgate-static.conf`）：

| 路径 | 处理 |
| --- | --- |
| `= /` | 返回 `home.html`（已有），**要加上安全响应头** |
| `/home.html`、`/models.html`、`/docs.html` | 静态文件（已有），**要加上安全响应头** |
| `/playground.html` | 静态文件，**新增**，响应头和其他页面相同 |
| `/connect.html` | 静态文件，响应头和其他页面相同；桌面客户端登录时打开，用户允许后把加密的密钥交给本机的客户端 |
| `/site/` | 静态文件，**新增**。缺了它所有页面都是空白 |
| `/brand/`、`/favicon.ico` | 静态文件（已有） |
| `/logo.png`、`/logo.svg` | 返回 `brand/` 里的 Fluxgate 标志，盖住 new-api 和 sub2api 自带的默认标志 |
| `/api/v1/`、`/v1/` | 转发给 sub2api（已有）。要关闭响应缓冲，Claude Code 的回复才能逐字显示 |
| `/client/` | Windows 客户端的安装包和 `latest.json`，见下面「客户端下载」。没发布时必须返回 404 |
| `/login`、`/register`、`/dashboard`、`/keys`、`/usage`、`/profile`、`/assets/` | 转发给 sub2api（已有） |

安全响应头建议放进一个共用的 snippet，三处都 include 它，以后只改一个地方：

```nginx
# snippets/fluxgate-site-headers.conf
add_header Content-Security-Policy "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; font-src 'self'; connect-src 'self'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'" always;
add_header Referrer-Policy "strict-origin-when-cross-origin" always;
add_header X-Content-Type-Options "nosniff" always;
```

```nginx
location = / {
    root /var/www/fluxgate;
    try_files /home.html =404;
    add_header Cache-Control "no-cache" always;
    include snippets/fluxgate-site-headers.conf;
}
location ~ ^/(models|home|docs|playground|connect)\.html$ {
    root /var/www/fluxgate;
    add_header Cache-Control "no-cache" always;
    include snippets/fluxgate-site-headers.conf;
}
location ^~ /site/ {
    root /var/www/fluxgate;
    add_header Cache-Control "public, max-age=31536000, immutable";
    include snippets/fluxgate-site-headers.conf;
}
```

这些页面和控制台同源，能读到控制台保存在浏览器里的登录令牌，所以 CSP 不能省，也不要为了加统计或客服脚本而放宽。location 里只要有自己的 `add_header`，nginx 就不再继承 server 级的响应头（例如 `X-Fluxgate-Mode`），还需要的要在 location 里再写一次。页面不加载用户头像，页头只显示名字的首字母。

静态资源用 `/site/` 而不用 `/assets/`，因为 `/assets/` 属于 sub2api 控制台。

可以删除：`/plaza/`，`/theme.css`、`/theme.js`、`/docs.js`，`deploy/nginx/fluxgate` 里注入 `gate-v2.js`、`fg-nav.js`、`fg-auth.js` 的 `sub_filter`，以及 `deploy/nginx/fluxgate-public-react-preview.conf`。新站不请求 `/api/pricing` 和 `/api/status`。

## 客户端下载

首页、文档和控制台（`/site/console-7/console.js`）会请求同源的 `/client/latest.json`，内容有效时才显示 Windows 客户端的下载入口。这些文件不在公开站的构建产物里，由 `deploy/sub2api-cutover/nginx/fluxgate-static.conf` 的 `/client/` 规则提供，目录里除下面三种名字以外的文件都是 404：

| 路径 | 发布时 | 没发布时 |
| --- | --- | --- |
| `/client/latest.json` | 200，`Content-Type: application/json`，`Cache-Control: no-cache` | 404，不能返回网页 |
| `/client/Fluxgate-Setup-<version>-x64.exe` | 安装包 | 404 |
| `/client/SHA256SUMS.txt` | 校验文件 | 404 |

```json
{ "version": "1.0.0", "file": "Fluxgate-Setup-1.0.0-x64.exe", "sha256": "<64 位小写十六进制>", "size": 264344933, "date": "2026-12-24" }
```

任何一项不满足，就当作没有发布，页面不显示入口，也不报错：

- `version` 是三段数字，每段 1 到 4 位。
- `file` 严格等于 `Fluxgate-Setup-<version>-x64.exe`。
- `sha256` 是 64 位小写十六进制，有大写就不接受。
- `size` 是字节数，正整数，不超过 4 GiB，不能写成字符串。
- `date` 是有效日期，格式 `YYYY-MM-DD`。
- 响应不超过 4 KB，不能重定向到别的域名。

多余的字段会被忽略。下载地址由站点用校验过的 `file` 拼成，不使用清单里的任何网址。发布、撤下和回退都用脚本，它先放安装包和 `SHA256SUMS.txt`，最后放 `latest.json`，不用重载 nginx：

```sh
sudo bash deploy/sub2api-cutover/scripts/publish-client.sh publish <安装包> <构建时记下的 SHA-256>   # 再发布旧版本就是回退
sudo bash deploy/sub2api-cutover/scripts/publish-client.sh withdraw                                # 撤下入口，安装包留在原处
CLIENT=published CLIENT_FULL=1 sh tools/deploy-check/download-check.sh https://fluxgate.tech       # 发布后检查，会下载安装包核对 SHA-256
```

请求是同源的，CSP 不用改。

没发布时，浏览器控制台会有一条 `/client/latest.json` 404 的记录，这是浏览器自己写的，属于正常情况。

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

## 仓库里还引用旧站的地方

| 位置 | 需要的改动 |
| --- | --- |
| `deploy/nginx/fluxgate`、`deploy/nginx/fluxgate-public.conf`、`deploy/nginx/fluxgate-public-react-preview.conf` | 见上面的 nginx 一节 |
| `deploy/sub2api-cutover/nginx/fluxgate-static.conf` | 见上面的 nginx 一节 |
| `tools/deploy-check/cutover-urls.tsv` | `/plaza/official.json` 和 `/brand/fg-nav.js` 不再存在；`/models.html` 里不再有 `model-plaza` 字样，改为检查 `Fluxgate`；新增一个 `/site/` 文件 |
| `deploy/sub2api-cutover/README.md`、`ROUTES.md`、`BASELINE.md`、`PINS.env.example`、`baseline/live-files.sha256` | 旧站文件的路径和校验值 |
| `docs/RELEASE.md` | 静态站一行改为 `site/`，去掉客户端版本号和下载地址；回滚步骤见本文 |
| `docs/DESKTOP-LOGIN.md`、`src/new-api/` 里的注释 | 随旧系统一起处理 |

## 上线后检查

- `/`、`/models.html`、`/docs.html`、`/playground.html` 返回 200，浏览器控制台没有报错（没发布客户端时，`/client/latest.json` 的 404 除外）。
- `/`、各个 `.html` 和任意一个 `/site/` 文件的响应都带有 `Content-Security-Policy` 和 `X-Content-Type-Options: nosniff`。
- 没发布客户端时，`/client/latest.json` 返回 404，页面里没有指向 `/client/`、安装包或 `SHA256SUMS` 的链接。发布后，首页和文档显示的版本、大小和 SHA-256 与实际文件一致，两个链接都能下载。
- 任何时候都没有指向 `/download/`、`/#download` 或 `fluxgate://` 的链接。构建后的浏览器检查会爬取全站确认。
- 未登录时模型广场能看到价格，并和后台配置的价格核对至少一个模型。
- 在 `/login` 登录后回到首页，右上角显示账号和余额。
- `/playground.html` 只显示停用说明；用 Claude Code 和自己的密钥发一条消息，回复逐字出现，`/usage` 里有对应记录。
- 未登录打开 `/keys` 会跳到 `/login?redirect=/keys`，登录后回到 `/keys`。
