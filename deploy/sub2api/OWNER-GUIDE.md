# 业主操作指南

只有业主本人能做下面两件事。所有操作都在这台 Windows 工作站上完成。本文只写路径，不写任何密码或口令。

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
