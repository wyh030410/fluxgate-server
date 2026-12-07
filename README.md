# Fluxgate 中转站

本仓库整理 fluxgate.tech 的可编辑代码与部署配置。生产运行环境在 Ubuntu 服务器，GitHub 用于版本管理。推送提交不会自动更新生产。

| 路径 | 内容 |
| --- | --- |
| web/ | 自定义首页、文档、模型广场、品牌资源，对应服务器 /var/www/fluxgate/ |
| src/new-api/ | NewAPI 完整源码，对应线上镜像 revision 04dfcbb7128982d78b63a2ecb15f6d20c7305f44，来源 QuantumNous/new-api |
| src/sub2api/ | Sub2API 完整源码，对应线上镜像 revision 9494105c7e350937a61bd78b3f913a5a10867f58，来源 Wei-Shaw/sub2api |
| deploy/new-api/ | 对应 /home/ubuntu/new-api/ 的 Compose 配置 |
| deploy/sub2api/ | 对应 /home/ubuntu/sub2api/ 的 Compose 配置，需同时使用主文件及 override |
| deploy/nginx/ | fluxgate 对应 /etc/nginx/sites-enabled/fluxgate，fluxgate-public.conf 对应 /etc/nginx/snippets/fluxgate-public.conf |

## 维护

静态页面可按文件发布，例如在仓库根目录执行 `scp web/docs.html fluxgate:/tmp/fluxgate-docs.html`，检查后用 `ssh fluxgate 'sudo install -m 644 /tmp/fluxgate-docs.html /var/www/fluxgate/docs.html'` 安装。Nginx 配置改动后先执行 nginx -t，成功后再 reload。

两个应用默认使用采集时的镜像摘要。改后端或内置前端时，从对应 src 子目录按上游 Dockerfile 构建新镜像，分别用 NEW_API_IMAGE 或 SUB2API_IMAGE 选择新版本，然后在对应服务器项目目录用 docker compose config -q 校验再发布。先启动 new-api 项目创建 new-api_default 网络，再启动 sub2api。保持现有项目名、目录和数据卷，Sub2API 的 override 保留线上 PostgreSQL 17。两个应用端口都默认仅监听回环地址。

运行所需的 .env、TLS 私钥、数据库、账号凭证及客户数据留在服务器。数据库中的渠道、计费和用户配置依赖独立的数据库备份恢复。部署到新机器需另行配置环境变量、数据库恢复、域名与证书。请保留各上游源码附带的许可证。
