# 业主操作指南

只有业主本人能做下面 A、B、C 三件事；D 是收到故障邮件时怎么办。所有操作都在这台 Windows 工作站上完成。本文只写路径，不写任何密码或口令。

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

- 2026-12-28 起管理后台可以从任何地方打开：`https://sub2api.fluxgate.tech`，用管理员邮箱、密码和手机验证器上的 6 位数字登录，直接到 `用户管理`。在 `https://fluxgate.tech` 用管理员账号登录后，控制台左侧菜单最上面也有 `管理后台`。这个网址不接受 Google 登录、管理员 API key 和注册。在公网主机用 Google 登录不会问手机验证码，所以管理员的 Google 账号自己要开两步验证。公网主机 `fluxgate.tech` 上的 `/api/v1/admin/` 仍然一律 404。
- 网址打不开时，还可以走 SSH 隧道。在 Git Bash 里运行下面的命令，保持窗口开着，然后在本机浏览器打开 `http://127.0.0.1:18092/login`：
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

上架 11 个模型（2026-12-23 你加上了 Opus 5.6 和 Sonnet 5.6；2026-12-24 去掉了 Sonnet 4.5，Anthropic 已在 2026-11-30 停用它，同一天加上了 Fable 5.2），都按官方美元价 × 0.3。切换当天如果 Opus 5.6 或 Sonnet 5.6 在真实上游账号上用不了，我们先不上架它，其余模型照常上线，coco 会告诉你。Opus 4.5 会在 2027-01-22 被 Anthropic 停用，要在那之前下架。

（2026-12-24：fast 的价格没有在真实上游上核对过，只有价卡和隔离栈的结果。）fast 模式：Opus 5.5 的请求带 `"speed": "fast"` 时按官方 fast 价（标准价的 2 倍，缓存同样加倍）× 0.3 计费；Opus 5.6 的 fast 在我们使用的第一方 Claude API 上不提供，请求会被上游拒绝；Fable 5.2 也支持 fast，同样是标准价的 2 倍；其余 8 款没有 fast 档。

官方价格变了怎么办：Sonnet 5、Opus 5.6 和 Sonnet 5.6 用的是固定价卡（分组里的同名价卡），官方调价后要手动改这几张价卡（还要同时改仓库里的官方价文件 `pricing/claude-flat-prices.json`，我们来提交）；其他 7 个模型自动跟随官方价。

## C. 切换当天：1.7 业主验收（网页流程，挡上线）

验收走网页流程，不用客户端：注册、领 key、用 Claude Code 发一次请求。步骤与 QA 清单 1.7 相同，RUNBOOK §10 第 4 步有同样一份。

用时：准备约 5 分钟，四步约 10 分钟。切站之后（RUNBOOK §10 第 2 步）由您本人做，**并且要等 QA 的 9.1 通过之后再做**：9.1 确认了正式新栈的分组确实能用上架的模型。QA 的 9.4、9.5、9.6 也要在这一天通过。全程不需要把密钥、密码或验证码发给任何人。

**准备（不算在四步里）**

- 电脑上要有 Claude Code：在 PowerShell 里运行 `claude --version`，能看到版本号就行。分组只接受 Claude Code（业主 2026-12-24 决定），操练场、curl 和其他软件都会被拒绝，不能用来验收。
- 用一个普通用户账号，不用管理员账号（管理员账号只在 SSH 隧道里用）。还没有的话，先在 https://fluxgate.tech/register 注册一个，用您自己能收信的邮箱。
- 新账号的余额是 0，发不了请求。按 A 节「生产新栈」的方法开隧道，打开 `http://127.0.0.1:18092/login` 用管理员登录，在 `用户管理` 里找到这个账号，点这一行的 `充值`，金额填 `1`（美元），备注写“业主验收”，确认。Claude Code 会随第一句话发送它自己的说明，所以一句“你好”的用量也有几万 token；1 美元一般够用，提示余额不足就再充 1 美元。

**四步**

1. **登录新站。** 浏览器打开 https://fluxgate.tech/login ，用这个普通账号登录。进去后左侧菜单有 `仪表盘`、`API 密钥`、`使用记录`。
2. **领 key。** 左侧菜单 `API 密钥` → `创建密钥` → `名称` 填 `owner-check`，`分组` 只选 `fluxgate-anthropic`（下拉里可能还有 `default`、`内测` 等别的分组，都不要选）→ `创建`，然后在列表里这把密钥那一行复制完整密钥。
3. **用 Claude Code 发一次请求。** 新开一个 PowerShell 窗口，把 `<你的key>` 整段（连同尖括号）换成刚复制的密钥，依次运行下面几行。含密钥的命令不要发给任何人，也不要截图。
   ```powershell
   $env:ANTHROPIC_BASE_URL = "https://fluxgate.tech"
   $env:ANTHROPIC_AUTH_TOKEN = "<你的key>"
   claude -p "你好" --model claude-sonnet-5 --setting-sources local
   ```
   最后的 `--setting-sources local` 让这一次不读您平时的 Claude Code 设置（例如 CC Switch 写进去的地址），否则请求可能发到别的地方。
   预期：一般一分钟内出现一段回复。出现错误提示时停下，把提示文字（不含密钥）告诉负责人。做完关掉这个窗口，设置就失效了，不影响您平时用的 Claude Code。
4. **在用量页看到这次请求，扣费等于官方价 × 0.3。** 左侧菜单 `使用记录`（刷新一次）。最上面就是刚才的请求：`API 密钥` 是 `owner-check`，`模型` 是 `claude-sonnet-5`，端点是 `/v1/messages`。Claude Code 可能另外发一两个小请求，所以多出一两行是正常的。
   - 在这一行「费用」金额右边的 ⓘ 上悬停，弹出 `费用明细`：`倍率` 应是 `0.3x`，`用户扣费` 应等于 `原始` × 0.3。`原始` 是按官方价算出的金额，包括缓存创建和缓存读取的费用。

四步都对就算通过。任何一步不对，停在那里，把画面截图（遮住密钥）告诉负责人，不要反复试。验收完在 `API 密钥` 页删除 `owner-check`：完整密钥会留在 PowerShell 的命令历史里，删除之前一直有效，删掉之后留下的值就失效了。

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

## D. 收到故障邮件时

GitHub 每约 10 分钟从外面检查一次网站和服务器。出故障时，您会收到一封 GitHub 的邮件，标题里有 `uptime` 和 `failed`。同一个故障约 3 小时提醒一次；网站完全打不开时，即使刚提醒过较小的问题，也会再发一封。恢复时不发邮件。

- 要收到邮件：在 GitHub 的 `Settings` → `Notifications` → `Actions` 里开着邮件通知。
- 收到后把邮件转告负责人，或按 RUNBOOK 第 8 节“收到告警先做什么”查。账号、上限和代理的问题见第 12 节，其中重新授权、改代理和退款只能由您本人做。
- 想知道现在是否正常：打开 https://fluxgate.tech/status.json ，`"state":"ok"` 且时间（UTC）在 20 分钟以内就是正常。修好后约 30 分钟才会变回 `ok`。
