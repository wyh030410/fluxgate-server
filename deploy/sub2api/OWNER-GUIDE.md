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

官方价格变了怎么办：Sonnet 5 和 Sonnet 4.5 用的是固定价卡（Sonnet 5 是分组里的同名价卡，Sonnet 4.5 是渠道里的区间价卡），官方调价后要手动改这两张价卡；其他 7 个模型自动跟随官方价。

## C. 安装桌面正式版 0.6.6（切换当天）

**等 coco 确认后再开始安装**：coco 先让各 bot 停掉相关程序、查好 C 盘空间（RUNBOOK §10 第 7 步第 4 项），告诉您可以开始，您再装。下面「给业主的说明」原样取自 `F:\fluxgate-tmp\sub2api-client\owner-install-note.md`（桌面 bot 整理，coco 批准，2026-12-22），没有改写；0.6.6 的安装程序还没有运行过，标「未验证」的地方都没有实测。

### 给业主的说明

**安装前**

- 在 Fluxgate 里选「退出」；右下角托盘里如果有 Fluxgate 图标，也要退出。
- 把 `%APPDATA%\FluxgateAgent` 整个文件夹复制一份到别处（在资源管理器地址栏输入 `%APPDATA%` 回车就能找到）。您的数据目录在默认位置，只需要复制这一个文件夹。
- 安装会清空 `F:\fluxgate` 这个文件夹。里面如果放过自己的文件，请先移走。
- 这次安装不需要管理员权限。安装包没有签名，Windows 可能提示「Windows 已保护你的电脑」（未验证是否会出现）。

**安装**

- 安装包文件名是 `Fluxgate-Setup-0.6.6-x64.exe`，SHA256：`0847a28768e674fd4113c7f2d20ae1523a38681854161750255b832797ebb531`。文件名或 SHA256 对不上就不要运行，告诉我们。
- 核对方法：在安装包所在的文件夹里打开 PowerShell，运行 `Get-FileHash .\Fluxgate-Setup-0.6.6-x64.exe`，把结果里的 Hash 和上面的值比对（不分大小写）。安装包没有签名，这个值是您在本机唯一的完整性检查。
- 如果 Windows 提示「Windows 已保护你的电脑」，要在 SHA256 对上之后才点「更多信息」再点「仍要运行」。
- 运行 0.6.6 安装包，安装目录保持原来的 `F:\fluxgate` 不改。
- 安装程序会先自动卸载旧版，再装新版。您的数据文件夹不会被动。
- 新版打开后，以前的会话不会显示（文件还在磁盘上），需要粘贴密钥重新连接。

**装好之后（这四步就是验收）**

1. 打开 Fluxgate。
2. 粘贴您的密钥，点连接。
3. 发一句话。
4. 看到回复。

四步都成了就算通过。任何一步不对，停在那里告诉我们，不用自己反复试。

**出问题时发给我们什么**

- 提示或界面的截图。
- `%APPDATA%\FluxgateAgent\logs` 这个文件夹（压缩后发）。只发给 coco，不要发到群里或别处：我们没有逐项确认过日志里一定不含登录令牌或密钥。
- 不要发密钥，截图里如果露出密钥请先遮住。

**安装失败时**

- 不要删除 `%APPDATA%\FluxgateAgent` 和您刚才复制的那一份。
- 先确认 Fluxgate 已经退出，再重新运行同一个 0.6.6 安装包，安装目录仍选 `F:\fluxgate`。
- 如果提示「Fluxgate 无法关闭」而 Fluxgate 明明已经退出，多半是 C 盘空间不够，请告诉我们，先不要反复重试。

**还是不行**

- 在 Windows 设置的「应用」里卸载 Fluxgate，重启电脑，再装一次。这时安装目录要自己重新选成 `F:\fluxgate`。卸载不会删除数据文件夹。
- 仍然失败就停下，把提示截图发给我们。不要装回 0.6.3，它连不上新服务。

### 哪些没有验证

| 内容 | 状态 |
|---|---|
| 正式包启动、粘贴密钥连新服务收发消息 | 未实测。正式包从未启动过；同一提交的测试包 12 月 22 日不带密钥运行过一次，界面和本地后端正常。业主安装后的四步是第一次验收 |
| 日志里不含登录令牌、刷新令牌、工作台密钥 | 未确认，没有做过逐项审查，所以日志只发给 coco |
| 日志在 `%APPDATA%\FluxgateAgent\logs` | 读代码得出（main.ts:157），未在业主电脑上查看 |
| 0.6.6 的安装、覆盖安装、卸载 | 未实测。同一套安装配置 12 月 9 日在这台电脑的测试目录里做过 0.6.3 的静默安装、覆盖安装和卸载，记录显示通过 |
| 手动点界面安装、装在 `F:\fluxgate`、从 0.6.3 升到 0.6.6 | 未实测 |
| 不需要管理员权限 | coco 只读查看：卸载登记只在当前用户下 |
| 数据目录在默认位置 | coco 只读查看：`data-location.txt` 指向默认位置，`storage-config.json` 不存在 |
| `F:\fluxgate` 里没有业主另放的文件 | coco 只看了顶层，没有往 `locales` 和 `resources` 里面看 |
| 重新运行同一个安装包能装上 | 读安装脚本得出；0.6.6 未验证 |
| 先卸载再装、卸载后要重新选目录 | 读安装脚本得出；0.6.6 未验证 |
| 用复制的数据文件夹恢复数据 | 未验证 |
| 重启电脑 | 一般做法，没有本项目的依据 |
| 「无法关闭」实为空间不足 | 读安装脚本得出（复制失败用的是同一句提示），未验证 |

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
