# 迁移基线（只读核对，2026-12-21）

本节对应 README §3「基线复核」。现网与仓库的差异都已列出，发布时按 `PINS.env` 和 `baseline/live-files.sha256` 复核。**出现任何漂移，暂停发布**。

## 1. 镜像

| 容器 | 现网镜像（`docker inspect .Image`） | 仓库 / 候选 | 差异 |
|---|---|---|---|
| sub2api | `weishaw/sub2api@sha256:2fae951d1050f0e0d4d62c1691af9ff919439201f3fec0b5ab7f4aefee83a8fa`，label version **0.2.26**，revision `9494105c7e350937a61bd78b3f913a5a10867f58` | `deploy/sub2api/docker-compose.yml` 钉的是同一个 digest；`src/sub2api` 源码的提交就是 `9494105`（上游标签 v0.2.26），只有 `VERSION` 文件仍写 0.2.25 | 源码与现网二进制同为 0.2.26（更正：此前写成「源码是 0.2.25」，依据是 VERSION 文件，不对）。gateway 的候选要钉新 digest 写进 `PINS.env`，再交 QA 和安全验收 |
| new-api | `fluxgate/new-api:usage-costs-843cd08-no11-rc-local`，image `sha256:2967eaa1ef75d2d0a9d0596f5ba5d88ac3f3aef0e716965951e305176fa611e4`，二进制 sha256 `1f63760f928899cd70624f128ab7522b1a502350fbbce0944d0e4326b0edac36` | 本地构建，tag 指向分支 `no11` 的 rc | 演练用的就是这个二进制（`fgdrill/new-api:prod-1f63760f`） |
| new-api postgres | `postgres:15` `sha256:868b5ee2…` | 同 | — |
| sub2api postgres | `postgres:17-alpine` `sha256:f9cf3e1f…` | 同 | — |
| sub2api redis | `redis:8-alpine` `sha256:87c61606…` | 同 | — |

## 2. nginx 与静态文件

- `/etc/nginx/sites-available/fluxgate` sha256 `72239927…`，与 `drill/pre-cutover/fluxgate` 逐字节一致。（2026-12-24T02:22Z 经业主同意加了 `location = /logo.png`，返回 `brand/logo.png`，其他没动；之前是 `18155d10…`。）`/etc/nginx/sites-available/pool` sha256 `80d71457…`，与 `nginx/pool.live.conf` 一致。`/etc/nginx/conf.d/` 为空。
- `/var/www/fluxgate` 是 PR #30（`ca0cb5a`）发布后的状态（2026-12-21T12:12:45Z）。全部文件 hash 见 [`baseline/live-files.sha256`](baseline/live-files.sha256)（`/download/` 不含在内）。
- **不在仓库里、但现网在用**的文件：
  - `home.html`（sha256 `8e15906c…`）：与仓库 `web/home.html` 相差 11 行（[差异](#3-homehtml-与-fg-authjs-差异)）。服务器上的人工修改从未入库。
  - `brand/fg-auth.js`（sha256 `da1b4f2d…`）：现网是 v5 代码，仓库是 v7（差 52 行）。
  - `brand/gate-v2.js`（sha256 `0ceec853…`）：nginx `sub_filter` 注入到 new-api SPA。
- 版本号不一致：nginx `sub_filter` 注入 `fg-auth.js?v=5`，现网 home.html 引 `?v=6`，仓库 home/models/docs 引 `?v=7`。PR #29 的 web 改动尚未发布。

## 3. home.html 与 fg-auth.js 差异

`home.html`：仓库 → 现网

- `#download` 锚点从 `<section>` 移到了版本说明段落。
- 现网**删掉了**安装包校验块：大小 258,413,809 字节、`Get-FileHash` 用法、SHA256 `E5123A9A…`、SmartScreen 提示。
- 引用从 `fg-auth.js?v=7` 改回了 `?v=6`。

`fg-auth.js`：仓库 v7 → 现网

- 现网**没有** 5 秒倒计时返回首页及其暂停逻辑（v7 有）。
- 现网**多了**一处 open-redirect 防护：`u.pathname.startsWith('//')` 返回 null。仓库 v7 没有这行，属于安全修复。web 改接 sub2api 时必须带上。

处理：这两处不在本次切流里改。web 交付的「接 sub2api 的首页和 fg-auth」应以**现网版本**为底，再合入 v7 的改动，交 security 复核后由 web 发版。

## 4. 现网配置事实（与切流相关）

- new-api：`BATCH_UPDATE_ENABLED=true`，间隔 5 秒（默认）。用户和 key 的额度增量先存在内存里，每 5 秒刷一次库。**收到 SIGTERM 时不刷批量缓存**（只写 `quota_data`）。演练实验 B 证实：停容器会丢掉最后一个周期的扣费（见 REHEARSAL.md）。
- new-api 唯一渠道 `sub2api-pool` 指向 `http://sub2api:8080`（docker 网络 `new-api_default`），所以现在所有模型调用都经过 sub2api。
- sub2api `.env` 权限 0600。`ADMIN_EMAIL` 和 `ADMIN_PASSWORD` 为空：首次启动生成了一次性管理员密码，**这条密码在 docker 日志里**（docker 日志没有轮转）。`SECURITY_URL_ALLOWLIST_ENABLED=false`；未设 `BIND_HOST`，即默认 127.0.0.1。
- sub2api：注册关闭；0 个支付渠道；0 张未完成订单；0 个优惠码，但 `promo_code_enabled=true`。
- 两个库的 `log_statement` 都是 `none`。
- `/home/ubuntu/backups/` 下有两个 0664 文件（`test-users-*.csv`、`options-pre-oidc-*.sql`）。**未改动**，等所有者决定（README §9）。
- 没有任何定时备份。docker 日志没有轮转。
- 有一个已退出的遗留容器 `no11-wallet-66b2`。

## 5. 版本四元组（S-old 现网与 T 候选）

| # | 项 | 值 | 来源 |
|---|---|---|---|
| 1 | 源码提交（现网二进制） | `9494105c7e350937a61bd78b3f913a5a10867f58` | 现网镜像的 revision label（阶段 1 只读核对） |
| 2 | 上游标签 | `0.2.26` | 现网镜像 label version |
| 3 | 仓库 VERSION 文件 | `0.2.25`（上游在 v0.2.26 标签上没有更新这个文件；仓库源码提交就是 `9494105`，即 0.2.26） | `src/sub2api/backend/cmd/server/VERSION` |
| 4 | T 候选 digest | **待 gateway 交付**；验收后写入 T 的 `.env`（`T_SUB2API_IMAGE`）和 `PINS.env`（`PIN_SUB2API_CANDIDATE_DIGEST`、`PIN_T_IMAGE_ID`） | gateway |

四项都要在发布日志里记一次。候选与 0.2.26 的差异（迁移、配置项、默认值）由 gateway 说明。演练里的 T 用的是现网同一 digest（`2fae951d…`），只为验证流程，不代表候选。
