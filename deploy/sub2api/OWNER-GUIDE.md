# 业主操作指南

只有业主本人能做下面三件事。所有操作都在这台 Windows 工作站上完成。本文只写路径，不写任何密码或口令。

## A. 接受管理员合规承诺

### 隔离栈（现在就可以做）

1. 在本机浏览器打开 `http://127.0.0.1:18090/login`。这是直连端口；18091 封锁了管理接口，不要用它。
2. 登录用的邮箱和密码在 `F:\fluxgate-build-tmp\sub2api-fresh\qa-access\qa-admin.txt`。这个文件夹只有 Windows 用户 wangy（以及 SYSTEM）能读，所以请用这个用户登录 Windows。
3. 登录后打开 `http://127.0.0.1:18090/admin/dashboard`，或者点任意一个管理菜单。这时会弹出无法关闭的对话框「部署与运营合规确认」，版本是 v2026.06.10。
4. 阅读承诺全文：
   - 对话框里有「在 GitHub 查看协议文件」的链接；
   - 仓库中也有一份：`src/sub2api/docs/legal/admin-compliance.zh.md`（英文版是 `admin-compliance.en.md`）；
   - 第四节第 3 项是关于 API 中转和转售的条款。
5. 在「请逐字输入以下确认短语」框里，按对话框显示的语言输入：
   - 中文：`我已阅读、理解并同意 Sub2API 部署与运营合规承诺`
   - 英文：`I have read, understood, and agree to the Sub2API Deployment and Operation Compliance Commitment`

   然后点「确认并继续」。如果不同意，点「退出登录」。
6. 在聊天里告诉我们已经完成。我们会只读地检查设置项 `admin_compliance_acknowledgement:<管理员 id>` 是否存在、版本是否为 v2026.06.10。

### 生产新栈（切换时）

- 管理后台不对公网开放：管理域名 `sub2api.fluxgate.tech` 在 nginx 里一律返回 403（`return 403;`），从外面访问任何路径都只会得到 403；公网主机 fluxgate.tech 上的管理接口也是关闭的（404）。
- 只能通过 SSH 隧道访问。在 Git Bash 里运行下面的命令，保持窗口开着，然后在本机浏览器打开 `http://127.0.0.1:18092/login`：
  ```sh
  ssh -N -L 18092:127.0.0.1:18092 fluxgate
  ```
  用完后在这个窗口按 Ctrl+C 关闭隧道。
  - 18092 是服务器上只听本机地址的 nginx 入口，它给管理页面加上和公网控制台相同的第二条 CSP，挡住所有第三方脚本（包括 Airwallex）。不要改用 18090（直连应用，没有这条 CSP），本地端口也保持 18092 不变（CSP 里写的是这个地址）。
- 管理员邮箱：部署时请告诉我们你要用哪个邮箱做后台管理员登录名（用你自己能收信的邮箱，不用 bot 或测试邮箱）。安装命令 `ops/gen-env.sh <邮箱>` 把它写进 `.env` 的 `ADMIN_EMAIL`，第一次启动时用它建管理员账号（RUNBOOK §1）。以后要换，请在后台里改。
- 账号：服务器上 `/opt/fluxgate-sub2api/.env` 里的 `ADMIN_EMAIL` 和 `ADMIN_PASSWORD` 两行，只有 root 可读。请通过 SSH 查看，不要复制到别处。
- 之后按上面第 3 到第 6 步操作，地址里的 18090 换成 18092。

接受承诺之后，生产新栈上你本人只再做下面几件事，其余后台设置由我们用管理 API 完成（详细步骤见 RUNBOOK §1“第 1 步”）。顺序不能换：先接受承诺，再建密钥。
1. 改管理员密码：`个人资料` → `修改密码`。新密码只由你自己保存，不要写在聊天、邮件或任何 bot 能读到的地方。**在你改密码之前，服务器上的 root（包括我们）可以用 `.env` 里的初始密码以管理员身份登录**；改了以后那个初始密码就失效了。
2. 给我们建一把管理密钥：`设置` → `安全与认证` → `管理员访问密钥`，名称 `step1-worker`，有效期填现在加 1 天，允许的 IP 留空，勾选全权访问并确认。完整密钥只显示一次。
3. 把密钥放到服务器上：在你自己的 SSH 会话里运行下面的命令，粘贴密钥后回车（屏幕上不显示）。不要发到聊天或邮件里。
   ```sh
   sudo bash -c 'umask 077; IFS= read -rs k; printf "%s
" "$k" > /root/fluxgate-step1.key'
   ```
   然后在聊天里说一声“已放好”。
4. 上游代理（保留现在用的 socks5 代理，上游在切换前后看到的出口地址不变）：如果你批准的上线确认单上有“worker 从 S-old 库复制代理凭据”这一行，这一项由我们做，你跳过。没有这一行的话，请你在 `IP管理` 页面自己建一个代理条目：名称 `s-old-socks5`，协议 socks5，填入现用代理的地址、端口、用户名和密码，`到期回退` 选“不回退”。这些信息不要发到聊天或邮件里。
5. 等我们说“可以录账号了”，录入上游账号：平台选 anthropic，**先选代理 `s-old-socks5`，再做 OAuth 授权**。分组和模型白名单不用填。如果忘了选代理就做了授权，请停下告诉我们，不要继续，也不要自己补选。

我们设置完、检查通过后会告诉你，请当天回到 `管理员访问密钥` 页面把 `step1-worker` 永久撤销。

分组倍率：我们按你定的三折，把分组 `fluxgate-anthropic` 的倍率设为 0.3，用户实际付的是官方美元价 × 0.3（PLAN §19）。它只是后台分组里的一个设置，你随时可以自己改。切换前检查（RUNBOOK §7 的 `check-models.sh`）要求它和仓库里 `ops/owner-decisions.env` 的值一致，所以以后改了倍率，请告诉我们，我们同时提交一行改动，否则下次检查会失败。

上架 11 个模型（2026-12-23 你加上了 Opus 5.6 和 Sonnet 5.6），都按官方美元价 × 0.3。切换当天如果 Opus 5.6 或 Sonnet 5.6 在真实上游账号上用不了，我们先不上架它，其余模型照常上线，coco 会告诉你。

fast 模式：Opus 5.5 的请求带 `"speed": "fast"` 时按官方 fast 价（标准价的 2 倍，缓存同样加倍）× 0.3 计费；Opus 5.6 的 fast 在我们使用的第一方 Claude API 上不提供，请求会被上游拒绝；其余 9 款没有 fast 档。

官方价格变了怎么办：Sonnet 5、Opus 5.6、Sonnet 5.6 和 Sonnet 4.5 用的是固定价卡（前三个是分组里的同名价卡，Sonnet 4.5 是渠道里的区间价卡），官方调价后要手动改这几张价卡（前三个还要同时改仓库里的官方价文件 `pricing/claude-flat-prices.json`，我们来提交）；其他 7 个模型自动跟随官方价。

## C. 切换当天：1.7 业主验收（网页流程，挡上线）

新系统不带客户端上线（业主 2026-12-23 决定），验收改为在网页上走一遍。步骤与 QA 清单 1.7 相同，RUNBOOK §10 第 4 步有同样一份。

用时：准备约 5 分钟，四步约 10 分钟。切站之后（RUNBOOK §10 第 2 步）由您本人做，**并且要等 QA 的 9.1 通过之后再做**：9.1 确认了正式新栈的分组确实能用上架的模型。QA 的 9.4、9.5、9.6 也要在这一天通过。全程不需要把密钥、密码或验证码发给任何人。

**准备（不算在四步里）**

- 用一个普通用户账号，不用管理员账号（管理员账号只在 SSH 隧道里用）。还没有的话，先在 https://fluxgate.tech/register 注册一个，用您自己能收信的邮箱。
- 新账号的余额是 0，发不了请求。按 A 节「生产新栈」的方法开隧道，打开 `http://127.0.0.1:18092/login` 用管理员登录，在 `用户管理` 里找到这个账号，点这一行的 `充值`，金额填 `1`（美元），备注写“业主验收”，确认。操练场发一句话时，回复返回之前会先预留最多约 0.06 美元，1 美元足够。

**四步**

1. **登录新站。** 浏览器打开 https://fluxgate.tech/login ，用这个普通账号登录。进去后左侧菜单有 `仪表盘`、`API 密钥`、`使用记录`。
2. **领 key。** 左侧菜单 `API 密钥` → `创建密钥` → `名称` 填 `owner-check`，`分组` 只选 `fluxgate-anthropic`（下拉里可能还有 `default`、`内测` 等别的分组，都不要选）→ `创建`。用操练场时不需要复制密钥；只有用第 3 步的备选命令时，才在列表里这把密钥那一行复制完整密钥。
3. **用这把 key 发一次请求。**
   - **首选：操练场。** 在同一个浏览器里打开 https://fluxgate.tech/playground.html （操练场，要保持登录）。`密钥` 选 `owner-check（fluxgate-anthropic）`，账号里有别的密钥时也必须选这一把；`模型` 任选一个；在输入框写一句短话，例如“你好”，点 `发送`，只发这一次。预期：几秒内出现一段回复。出现错误提示时停下，把提示文字告诉 coco。
   - **备选：命令行**（操练场打不开或报错时用）。下面的命令只发一次请求。把 `<你的key>` 整段（连同尖括号）换成刚复制的密钥再运行；含密钥的命令不要发给任何人，也不要截图。
     - Windows（PowerShell，用 `curl.exe`）：
       ```powershell
       '{"model":"claude-sonnet-4-5-20250929","max_tokens":20,"messages":[{"role":"user","content":"hello"}]}' | curl.exe -sS https://fluxgate.tech/v1/messages -H "x-api-key: <你的key>" -H "anthropic-version: 2023-06-01" -H "content-type: application/json" --data-binary '@-'
       ```
     - Linux（终端，用 `curl`）：
       ```sh
       curl -sS https://fluxgate.tech/v1/messages -H 'x-api-key: <你的key>' -H 'anthropic-version: 2023-06-01' -H 'content-type: application/json' -d '{"model":"claude-sonnet-4-5-20250929","max_tokens":20,"messages":[{"role":"user","content":"hello"}]}'
       ```
     预期：返回一段 JSON，里面有 `"type":"message"`、一段回复文字，以及 `"usage"` 里的 `input_tokens` 和 `output_tokens`（记下这两个数）。如果返回的是 `error`，停下，把错误那一行（不含密钥）告诉 coco。
4. **在用量页看到这次请求，扣费等于官方价 × 0.3。** 左侧菜单 `使用记录`（刷新一次）。最上面一行就是刚才的请求：`API 密钥` 是 `owner-check`，`模型` 是第 3 步选的模型；端点是 `/v1/chat/completions`（操练场）或 `/v1/messages`（备选命令）。
   - 在第一行「费用」金额右边的 ⓘ 上悬停，弹出 `费用明细`：`倍率` 应是 `0.3x`，`用户扣费` 应等于 `原始` × 0.3。`原始` 是按官方价算出的金额。
   - 只对备选命令的补充：`原始` 也可以自己算。Sonnet 4.5 的官方价是输入 3 美元、输出 15 美元每百万 token，所以 `原始` = 输入 token × 3 ÷ 1000000 + 输出 token × 15 ÷ 1000000（token 数用第 3 步记下的两个数，也可以看 `Token` 那一格）。例：输入 8、输出 20 时，`原始` 是 0.000324，`用户扣费` 是 0.0000972，`费用` 列显示 `$0.000097`。如果 `费用明细` 里的 `缓存创建费用` 或 `缓存读取费用` 不是 0，就不用 token 数重算，直接核对 `用户扣费` 等于 `费用明细` 里显示的 `原始` × 0.3。

四步都对就算通过。任何一步不对，停在那里，把画面截图（遮住密钥）告诉 coco，不要反复试。验收完在 `API 密钥` 页删除 `owner-check`：用操练场时，页面会把完整密钥取到浏览器里；用备选命令时，完整密钥会留在 PowerShell 或 Linux 终端的命令历史里。这把密钥在删除之前一直有效，删掉之后这些地方留下的值就失效了。

## B. 生成备份密钥（切换前做一次）

一句话：用一条命令生成备份密钥，设一个只有你知道的强口令（至少 20 个随机字符，或 6 个 diceware 单词，存在你的密码管理器里），把私钥文件另存一份到密码管理器或 U 盘，并在每季度的恢复演练时来输入口令。

1. 打开 Git Bash，先运行下面的命令，让 gpg-agent 不缓存口令（安全复核 S5）。否则口令输入一次后会留在 gpg-agent 里，这台机器上以同一 Windows 用户运行的任何程序都能在之后直接解密，不再需要口令：
   ```sh
   mkdir -p /f/owner-keys/fluxgate-backup/gnupg && chmod 700 /f/owner-keys/fluxgate-backup/gnupg
   printf 'default-cache-ttl 0\nmax-cache-ttl 0\n' > /f/owner-keys/fluxgate-backup/gnupg/gpg-agent.conf
   gpgconf --homedir /f/owner-keys/fluxgate-backup/gnupg --kill gpg-agent
   ```
   然后生成密钥。gpg 会两次提示输入口令，请输入你新生成的口令：
   ```sh
   gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --pinentry-mode loopback --quick-generate-key "Fluxgate sub2api backup" rsa4096 encrypt never
   ```
   - `F:\owner-keys\` 不在任何 bot 或 worker 的目录下（例如 `F:\fluxgate-*`、`F:\OrcaBots`），也不在同步文件夹里。不要把它移到这些地方。
   - 口令不要写进任何文件、环境变量或聊天，也不要告诉任何 bot 或 worker。这台机器上的所有 bot 都以同一个 Windows 用户运行，文件夹权限挡不住它们。
   - 检查缓存确实关闭：`cat /f/owner-keys/fluxgate-backup/gnupg/gpg-agent.conf` 应显示上面两行。
2. 导出公钥，交给我们。公钥不是秘密：
   ```sh
   mkdir -p /f/fluxgate-build-tmp/sub2api-fresh/owner-pubkey
   gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --armor --export "Fluxgate sub2api backup" > /f/fluxgate-build-tmp/sub2api-fresh/owner-pubkey/backup-pubkey.asc
   ```
   然后告诉我们文件已经放好。我们会把它放进 `ops/backup-pubkey.asc`，并在 `.env` 里填好 `BACKUP_GPG_FPR`。
3. 把私钥另存一份（导出的文件仍受口令保护），存进密码管理器作为附件，或者存到 U 盘。下面以 U 盘盘符 E: 为例：
   ```sh
   gpg --homedir /f/owner-keys/fluxgate-backup/gnupg --pinentry-mode loopback --armor --export-secret-keys "Fluxgate sub2api backup" > /e/fluxgate-backup-secret.asc
   gpgconf --homedir /f/owner-keys/fluxgate-backup/gnupg --kill gpg-agent
   ```
   - 每次用完私钥（生成、导出、演练解密）都运行最后这条 `gpgconf ... --kill gpg-agent`，让 gpg-agent 退出，内存里不留任何东西。
   - 建议（不强制）：平时只把私钥放在密码管理器或 U 盘里，演练时才拿出来。
4. 每季度的恢复演练由我们安排，你在场输入口令，步骤见 RUNBOOK §3。演练开始前我们会确认 `gpg-agent.conf` 仍是上面两行，结束后运行 `--kill gpg-agent`。

在你完成之前，隔离栈继续使用它自己的测试密钥对。那对密钥只用于测试，和生产无关。
