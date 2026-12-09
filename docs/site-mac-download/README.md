# 官网客户端下载入口验证

2026 年 12 月 9 日在独立工作区验证。浏览器使用 Orca 内置 Chromium。工作分支基于本地记录的 `origin/main`（`defb58aa7258424f7aff571acd26467c0aa002eb`）。

| 路由 | 操作 | 结果 |
| --- | --- | --- |
| `/#download` | 桌面 1280 × 900 打开下载区，查看两个平台的按钮，点击 Windows，展开常见问题中的系统支持条目 | 两个按钮并列，均高 44 px，无横向溢出。Windows 点击请求既有安装包路由。macOS 显示禁用及待确认状态，常见问题使用相同状态文案。 |
| `/` → `/#download` | 手机 390 × 844、触摸模式，打开菜单并点「下载客户端」。收起菜单后检查下载区，尝试点 macOS 和 Windows | 导航到 `#download`。两列并排且无横向溢出，两个按钮均高 44 px。浏览器阻止激活禁用的 macOS 按钮。Windows 点击请求既有安装包路由。 |
| `/models.html` → `/#download` | 桌面点击「使用 Windows 客户端」 | 进入首页下载区。 |
| `/home.html` | 桌面直接打开静态首页，检查浏览器无障碍树 | Windows 是可操作链接，macOS 是禁用按钮。 |

截图：[桌面 1280 × 900](desktop.png) · [手机 390 × 844](mobile.png)。

## 发布证据与限制

- 官网首页静态源文件和线上 `/home.html` 均只给出 Windows 安装包链接。本次未获得可核验的 macOS 正式发布地址或安装包，因此无法执行下载、解包和 Mach-O 架构检查。页面显示「正式下载待提供，芯片兼容性待确认」，按钮没有链接。 [线上首页](https://fluxgate.tech/home.html)
- 本地使用静态站点预览，`/` 映射到 `/home.html`，安装包请求重定向到既有官网 URL。浏览器在两种视口均触发 Windows 请求。对生产地址的完整下载仍待验证，直接下载尝试遇到连接失败。 [Windows 安装包](https://fluxgate.tech/download/Fluxgate-Setup-latest-x64.exe)
- 本地 `node --test 'tools/**/*.test.mjs'` 通过 11 项。需要独立客户端检出和 new-api 二进制的两项按仓库配置跳过。
