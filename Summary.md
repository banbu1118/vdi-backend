# OpenDesk Project 项目总结

## 一、项目定位

OpenDesk 是一套 **VDI 云桌面管理平台**：以 Proxmox VE（PVE）为虚拟化底座，统一管理虚拟机、模板、快照与用户分配，通过 RDP Gateway + Guacamole 提供桌面访问能力，并集成 OIDC 单点登录。后端为 Express（ESM），前端为 Vue（构建产物在 `dist/`），由 PM2 托管，按版本目录 + `current` 软链的方式实现在线升级与回滚。

- 部署根目录：`/root/opendesk-project`
- 当前版本：`1.6.4`（`current -> releases/1.6.4`）
- 运行方式：PM2 进程 `vdi`，入口 `src/index.js`，读取版本共享目录 `shared/`

## 二、技术栈

| 层 | 技术 |
|---|---|
| 后端 | Node.js（ESM）、Express 5、Sequelize + SQLite3 |
| 前端 | Vue 构建产物（`dist/` 静态托管，SPA 回退到 `index.html`） |
| 虚拟化 | Proxmox VE REST API |
| 远程桌面 | Guacamole（guacamole-lite / guacamoleJwt 隧道）、rdpgw（RDP Gateway） |
| 认证 | JWT、OIDC Provider（oidc-provider，端口 3001）、bcrypt |
| 通信 | HTTPS（自签证书自动续期）、HTTP 80 重定向到 HTTPS |
| 运维 | PM2、Bash 脚本、R2 对象存储分发升级包 |

## 三、目录结构与版本模型

```
/root/opendesk-project/
├── package.json        # 命令入口（委托到 scripts/）
├── scripts/            # 运维脚本（pack / deploy / rollback / reset-data，升级不覆盖）
├── current -> releases/<版本>   # 当前生效版本（软链，必须用相对路径）
├── releases/<版本>/    # 各版本完整代码（含 node_modules、dist、ecosystem.config.js）
├── shared/             # 跨版本共享数据，升级不动
│   ├── config.json / config-init.json
│   ├── pve.sqlite / tasks.json
│   ├── .keys/、cert/、logs/
└── tmp/                # 升级过程临时文件
```

核心思想：**代码版本化、数据集中化**。`releases/` 可整体替换，业务数据与密钥始终放在 `shared/`。

## 四、核心功能模块

后端路由统一前缀 `/api/v1`：

| 模块 | 主要能力 |
|---|---|
| `auth` | 登录/登出、JWT、健康检查、密码修改、单点登录、防暴力破解（5 次失败锁定 30 分钟） |
| `vm` | 虚拟机同步、开关机/重启、快照创建与回滚、克隆模板、模板导入导出、改密、改 IP/RDP 端口、分配用户 |
| `vmgroup` | 虚拟机组管理与分组授权 |
| `users` / `usergroup` | 用户、用户组、角色（admin/user）、状态与登录策略 |
| `tasks` | PVE 异步任务轮询、任务查询与清理 |
| `setting` | 系统设置（IP、网关、RDP 参数、并发限制等） |
| `guacamole` | Guacamole 连接与 Token 下发 |
| `system` | 系统初始化、证书、网络配置 |

关键机制：
- **OIDC**：内置 OIDC Provider 供 rdpgw 使用，客户端密钥启动时生成并写入配置。
- **RDP 网关**：根据 `HOST_IP`/`GW_*` 动态生成 rdpgw 配置与回调地址。
- **证书**：启动时自动检查/续期自签证书，供 HTTPS 与 OIDC 使用。
- **心跳与清理**：心跳检测用户在线状态；定时清理过期任务。
- **用户策略**：直连、公网登录、USB/硬盘/音频/打印/剪贴板重定向、MFA 等均按用户配置。

## 五、配置与数据

`shared/config.json` 关键字段（模板 `config-init.json`）：
- PVE：`PVE_HOST`、`PVE_PORT`、`PVE_USER`、`PVE_PASSWORD`
- 服务：`HOST_IP`、`PORT`(443)、`OIDC_PORT`(3001)、`CONCURRENCY_LIMIT`
- 网关：`GW_HOST`、`GW_PORT`、`GW_PUBLIC_HOST`、`GW_PUBLIC_PORT`
- 密钥：`JWT_SECRET`、`OIDC_CLIENT_SECRET`、`OIDC_ADMIN_PASSWORD`、`guacamole_SECRET`
- 网络静态配置：`IP_MODE`、`IP_ADDRESS`、`IP_NETMASK`、`IP_GATEWAY`、`IP_DNS`
- RDP 渲染：`RDP_CODER`、`RDP_GDI`

数据模型：`User`、`UserGroup`、`VM`、`VMGroup`（用户↔组、VM↔组、用户↔VM 分配），SQLite 持久化于 `shared/pve.sqlite`。

## 六、运维流程（npm 脚本）

| 命令 | 作用 |
|---|---|
| `npm run pack [-- --bump patch]` | 打包，生成 `update.json`（仅 4 字段）+ `update.tar.gz`（含 node_modules，白名单） |
| `npm run deploy` | 从 R2 拉取更新，停服→备份库→校验 sha256→解压→原子切链→启动→健康检查，失败自动回滚 |
| `npm run rollback [-- 1.6.2] [--db <备份>]` | 回滚到指定版本，可选恢复数据库备份 |
| `npm run reset-data [-- --force]` | 清空数据库/任务/配置，用模板重建 `config.json`，执行后服务保持停止 |
| `npm run reset-admin` | 重置管理员密码（交互式，最少 6 位） |

升级硬约束：全程停服、切换期间禁止 DB 写入、失败必须回滚数据库、成功后清理旧版本（默认保留最新 5 个）、升级源固定为 `https://r2.opendesk.top/update.json`。

PM2：`pm2 start current/ecosystem.config.js`；重装进程须 `pm2 delete vdi` 后再 `start`（避免旧 cwd 失效）；`ecosystem.config.js` 使用 ESM 具名导出并注入 `APP_SHARED`。

## 七、关键风险与注意事项

1. **删除软链不能带斜杠**：`rm current` ✅；`rm -rf current/` ❌ 会删光目标版本目录。
2. **`current` 必须是指向 `releases/<版本>` 的相对路径软链**，否则升级/回滚/启动全部失效。
3. **升级会全量替换版本目录**，运维脚本只放根目录 `scripts/`；升级包不得含 `config.json`/`pve.sqlite`/`.keys`/`cert`/`logs`。
4. **升级包必须内置 `node_modules` 与 `ecosystem.config.js`**，服务端不执行 `npm install`。
5. **版本目录就是回滚能力**，删旧版本前先 `readlink current`，建议保留 1~2 个回滚点。
6. 删旧版本后可用 `pm2 describe vdi` 确认 `cwd` 有效；无需 `pm2 save`。
7. 迁移建议用 tar over ssh 或 rsync（`scp -r` 不处理软链且会合并覆盖）；迁移后需改 `HOST_IP`/`IP_ADDRESS`。

## 八、一句话概括

一个面向私有云桌面交付的 **PVE + RDP 网关 + OIDC** 全栈管理平台，采用 `releases/current/shared` 版本化部署与一键打包、在线升级、自动回滚的运维体系。
