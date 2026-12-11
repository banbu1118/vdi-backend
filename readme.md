# OpenDesk Project 运维手册

本文档汇总**打包、升级、回滚、迁移**的全部命令及注意事项。

部署根目录：`/root/opendesk-project`

## 目录结构

```
/root/opendesk-project/
├── package.json              # 命令入口（npm run xxx）
├── scripts/                  # 运维脚本（唯一位置，部署不会覆盖）
│   ├── pack.sh               # 打包
│   ├── deploy.sh             # 升级
│   └── rollback.sh           # 回滚
├── current -> releases/<版本>  # 当前生效版本（软链）
├── releases/
│   ├── 1.6.2/                # 各版本应用代码（含 node_modules）
│   └── 1.6.3/
└── shared/                   # 跨版本共享数据（升级不动）
    ├── config.json
    ├── pve.sqlite
    ├── tasks.json
    ├── .keys/
    ├── cert/
    └── logs/
```

## 一、打包

在项目根目录执行：

```bash
cd /root/opendesk-project
```

### 常用命令

```bash
# 打包当前版本（版本号取 current/package.json）
npm run pack

# 先递增版本号再打包（最常用）
npm run pack -- --bump patch     # 1.6.3 -> 1.6.4
npm run pack -- --bump minor     # 1.6.3 -> 1.7.0
npm run pack -- --bump major     # 1.6.3 -> 2.0.0

# 指定输出目录（建议放项目根下，避免污染 release 目录）
npm run pack -- --bump patch --output /root/opendesk-project/pack-1.6.4

# 指定升级包可升级的最低版本（默认 0.0.0，即任意版本可升）
npm run pack -- --min-version 1.6.0

# 指定包下载地址（默认 https://r2.opendesk.top/update.tar.gz）
npm run pack -- --package-url https://r2.opendesk.top/update.tar.gz

# 打包指定目录（不等同 current）
npm run pack -- --src /root/opendesk-project/releases/1.6.3
```

### 参数说明

| 参数 | 说明 | 默认值 |
|---|---|---|
| `--bump patch\|minor\|major` | 递增版本号后再打包（同步 package.json 与 package-lock.json） | 不递增 |
| `--min-version` | update.json 中的 `minVersion` | `0.0.0` |
| `--package-url` | update.json 中的 `packageUrl` | `https://r2.opendesk.top/update.tar.gz` |
| `--output` | 产物输出目录 | `/root/opendesk-project/pack-output` |
| `--src` | 要打包的源码目录 | `current` |

### 产物

```
<output>/update.json     # 仅四个字段：latestVersion / minVersion / packageUrl / packageSha256
<output>/update.tar.gz   # 完整升级包（含 node_modules）
```

打包白名单（只包含这些，不会夹带敏感数据）：

```
package.json  package-lock.json  ecosystem.config.js
src/  dist/  node_modules/  scripts/reset-admin.js
```

### 上传到 R2

把产物按固定路径覆盖上传：

| 本地文件 | R2 地址 |
|---|---|
| `update.json` | `https://r2.opendesk.top/update.json` |
| `update.tar.gz` | `https://r2.opendesk.top/update.tar.gz` |

## 二、升级

```bash
cd /root/opendesk-project
npm run deploy
```

不需要参数。流程如下：

1. 下载 `update.json`，读取 `latestVersion / minVersion / packageUrl / packageSha256`
2. 版本判断：已是最高版本 → 直接退出；低于 `minVersion` → 拒绝升级
3. **停服**（`pm2 delete vdi`，切换期间无数据库写入）
4. 备份数据库到 `shared/pve.sqlite.bak.<时间戳>`
5. 下载升级包并**校验 sha256**
6. 解压、校验必需文件、落到 `releases/<新版本>/`（确认包完整后才清理同名旧目录）
7. **原子切换** `current` 软链
8. `pm2 start` + 健康检查（最多 60 秒）
9. 成功后清理旧版本（保留最新 5 个）、删除本次数据库备份、`pm2 save`

**失败自动回滚**：sha 校验失败、缺文件、启动失败、健康检查失败 → 自动切回原版本、重启服务、恢复数据库备份。

## 三、回滚

```bash
cd /root/opendesk-project

# 列出可回滚的版本（只读，不做任何改动）
npm run rollback

# 回滚到指定版本
npm run rollback -- 1.6.2

# 回滚到指定版本，并同时恢复某个数据库备份
npm run rollback -- 1.6.2 --db /root/opendesk-project/shared/pve.sqlite.bak.20261126131859
```

参数说明：

| 参数 | 说明 |
|---|---|
| `<版本>` | 目标版本号，对应 `releases/<版本>/` |
| `--db <文件>` | 可选。切换版本的同时用该备份覆盖 `shared/pve.sqlite`；不带则数据库不动 |

流程：

1. 校验目标版本目录存在且完整（package.json / src / node_modules / ecosystem.config.js）
2. 备份当前数据库到 `shared/pve.sqlite.pre-rollback.<当前版本>.<时间戳>`
3. 停服 → 原子切换 `current` → 可选恢复数据库 → 启动 → 健康检查
4. 任一步失败自动切回原版本并恢复数据库

> 只回滚代码通常不需要 `--db`；只有新版本做过不可逆的数据库结构/数据变更时才需要。

## 四、服务启动与管理（PM2）

目录改造后统一使用 `ecosystem.config.js`，不再手写 `src/index.js` 和 `--name` 等参数。

```bash
cd /root/opendesk-project

# 启动/重建进程（原 pm2 start src/index.js --name vdi）
pm2 start current/ecosystem.config.js

# 开机自启（只需执行一次；已注册过就不用再跑）
pm2 startup

# 保存进程列表（重启后自动恢复）
pm2 save

# 查看
pm2 list
```

日常操作：

```bash
pm2 restart vdi        # 重启（会重新读取 config.json）
pm2 reload vdi         # 平滑重载
pm2 logs vdi           # 查看日志
pm2 describe vdi       # 查看 cwd / env 是否正确
```

旧命令参数对照：

| 旧命令 | 现在对应的位置 |
|---|---|
| `src/index.js` | ecosystem 的 `script: 'src/index.js'` + `cwd: '/root/opendesk-project/current'` |
| `--name vdi` | `name: 'vdi'` |
| 数据目录（原本无） | 自动注入 `APP_SHARED=/root/opendesk-project/shared` |
| `--output /dev/null --error /dev/null` | 目前未配置，PM2 日志写到 `~/.pm2/logs/vdi-*.log`；如需恢复旧行为，在 ecosystem 中加 `out_file` / `error_file` 为 `/dev/null` |

> `pm2 startup` 已注册过（`pm2-root.service`），可用 `systemctl status pm2-root` 确认，无需重复执行。
> 应用自身日志在 `shared/logs/`，PM2 日志只记录 stdout/stderr（启动崩溃堆栈），排查时有用。

## 五、current 丢失的恢复

`current` 只是指向 `releases/<版本>/` 的软链，删掉后**数据和代码都不会丢**（数据在 `shared/`，代码在各版本目录里），重建软链即可。

### 恢复到最新版本

```bash
cd /root/opendesk-project

# 1. 看有哪些版本可用
ls -1 releases/

# 2. 重建软链，指向最新版本
ln -s "releases/$(ls -1 releases/ | sort -rV | head -n1)" current

# 3. 确认软链有效
ls -ld current && ls current/package.json

# 4. 重建进程（原进程 cwd 已失效，必须 delete 后重新 start）
pm2 delete vdi 2>/dev/null
pm2 start current/ecosystem.config.js
pm2 save

# 5. 验证
wget -q --no-check-certificate -O /dev/null https://127.0.0.1/api/v1/auth/health && echo OK
```

### 恢复到指定版本

```bash
cd /root/opendesk-project
ln -s releases/1.6.2 current          # 换成你要的版本号
pm2 delete vdi 2>/dev/null; pm2 start current/ecosystem.config.js; pm2 save
```

### 要点

1. **必须 `pm2 delete` 再 `start`**，不能只 `pm2 restart`——旧进程的 cwd 可能已失效，pm2 元数据里会残留 `(deleted)` 路径。
2. 软链目标用**相对路径** `releases/<版本>`，不要写绝对路径（整体搬迁后会失效）。
3. 删除软链不要带斜杠：`rm current` ✅；`rm -rf current/` ❌ 会顺着软链删光目标版本目录。
4. 可用 `pm2 describe vdi` 查看 `cwd` 是否已变成 `(deleted)`；若已失效，按上面第 4 步重建进程。

## 六、项目迁移（拷贝到另一台机器）

把整套目录（`releases/`、`shared/`、`scripts/` 及 `current` 软链）复制到新机器，例如 `192.168.1.112`。

### 为什么不能用 scp -r

```bash
scp -r opendesk-project root@192.168.1.112:/root/     # ❌ 会失败
```

1. `current` 是软链（`current -> releases/1.6.4`）。OpenSSH 9.0+ 的 `scp` 默认走 SFTP 协议，上传目录时只处理普通文件，遇到软链直接报
   `scp: local "opendesk-project/current" is not a regular file`。
2. 目标机已有同名目录时，`scp -r` 是**合并覆盖**语义，会把两台机器的文件混在一起，可能覆盖掉目标机的 `shared/config.json`、`pve.sqlite`。
3. 即使绕过软链，被"跟随"拷贝的 `current` 会变成 61MB 实体目录，之后在线升级的 `mv -Tf` 切换会报 `cannot overwrite directory with non-directory`。

### 方式一：tar 走 ssh（推荐，无需额外依赖）

```bash
# 0) 源机：服务运行中先停服，避免拷到写入一半的 SQLite
pm2 stop vdi

# 1) 源机：先把远端旧目录挪走，避免合并覆盖
ssh root@192.168.1.112 'mv /root/opendesk-project /root/opendesk-project.bak.$(date +%Y%m%d%H%M%S) 2>/dev/null || true'

# 2) 流式打包传输（tar 默认把软链按软链存，不会展开成实体目录）
tar -C /root -czf - opendesk-project | ssh root@192.168.1.112 'tar -C /root -xzf -'

# 3) 校验：必须看到 current -> releases/<版本>
ssh root@192.168.1.112 'ls -l /root/opendesk-project/current'
```

### 方式二：rsync

```bash
apt-get install -y rsync        # 两台都装

rsync -aHAX --numeric-ids --info=progress2 \
  /root/opendesk-project/ root@192.168.1.112:/root/opendesk-project/
```

源路径结尾的 `/` 表示"拷贝目录内容"，不写会多套一层 `opendesk-project/`。

### 迁移后检查清单

| 项 | 要求 |
|---|---|
| `current` | 必须是软链，且指向存在的 `releases/<版本>`；否则升级/回滚全部失效 |
| `shared/config.json` | 改 `HOST_IP` / `IP_ADDRESS`（如 `192.168.1.60` → `192.168.1.112`），否则 OIDC 回调、rdpgw 配置仍指向旧地址 |
| `PVE_HOST` | 仍接管同一台 PVE 可保留；两台机器同时接管同一 PVE 会重复下发任务 |
| 密钥 | JWT / OIDC / guacamole 密钥随目录一起复制，两机密钥相同；仅做备份无妨，长期并存需区分 |
| 运行时 | 目标机需安装 node（源机 v24.15.0）与 pm2（7.1.2） |
| 启动 | `pm2 start /root/opendesk-project/current/ecosystem.config.js && pm2 save && pm2 startup` |
| ecosystem 路径 | `cwd` 与 `APP_SHARED` 写死为 `/root/opendesk-project/...`，新机路径一致则无需修改 |

## 七、旧版本清理

旧版本目录就是**回滚能力本身**。R2 上只有最新包，删光旧版本后就无法 `npm run rollback`，因此建议保留 **1~2 个**旧版本作为回滚点。

| 项 | 值 |
|---|---|
| 每个版本占用 | 约 **61MB**（含 node_modules） |
| 自动保留策略 | 部署成功后自动保留最新 **5** 个（`deploy.sh` 的 `KEEP_RELEASES=5`） |

### 删除指定版本

```bash
cd /root/opendesk-project
readlink current                    # 先确认当前版本，例如 releases/1.6.4
rm -rf releases/1.6.2               # 删除指定旧版本
```

### 批量只保留最近 2 个（自动跳过 current）

```bash
cd /root/opendesk-project
CUR=$(basename "$(readlink current)")
for v in $(ls -1 releases | sort -rV | tail -n +3); do
  [ "$v" != "$CUR" ] && rm -rf "releases/$v"
done
```

### 修改自动保留数量

```bash
# 改为只保留最新 2 个
sed -i 's/^KEEP_RELEASES=5/KEEP_RELEASES=2/' /root/opendesk-project/scripts/deploy.sh
```

### 顺带清理数据库备份

```bash
ls -lh /root/opendesk-project/shared/ | grep -E "bak|pre-rollback"
# 确认无用后再删
rm -f /root/opendesk-project/shared/pve.sqlite.bak.*
```

### 要点

1. 删之前必须用 `readlink current` 确认，不要删掉软链指向的目录，否则服务立刻不可用。
2. 删完可用 `pm2 describe vdi` 确认 `cwd` 仍指向存在的目录。
3. 删除旧版本不影响运行中的进程和 pm2 记录，无需 `pm2 save`。

## 八、数据初始化（清空数据）

把系统恢复到出厂状态：清空数据库、任务队列和配置，并用模板重新生成 `config.json`。

> ⚠️ 此操作**不可撤销**，会删除全部业务数据。执行前请确认已无保留价值。

### 命令

```bash
cd /root/opendesk-project

# 交互式（需输入 yes 确认）
npm run reset-data

# 跳过确认（自动化场景）
npm run reset-data -- --force

# 查看说明
npm run reset-data -- --help
```

### 执行动作

1. `pm2 stop vdi` 停止服务（释放 sqlite 文件句柄）
2. 删除 `shared/pve.sqlite`（含 `-wal` / `-shm`）
3. 删除 `shared/tasks.json`
4. 删除 `shared/config.json`
5. 用 `shared/config-init.json` 生成新的 `config.json`（临时文件 + rename 原子替换，权限 600）

**执行后服务保持 stopped 状态，不会自动重启。** 需要时手动启动：

```bash
pm2 start /root/opendesk-project/current/ecosystem.config.js
```

### 安全保护

| 保护 | 说明 |
|---|---|
| 交互确认 | 必须输入完整 `yes`，否则直接中止 |
| 模板校验 | 找不到 `config-init.json` 即退出，不会删了配置却没新配置 |
| current 校验 | `current` 缺失或悬空时拒绝执行 |
| 影响范围 | 只动上述 4 类文件；`.keys/`、`cert/`、`logs/` 不受影响 |

## 九、其他常用命令

```bash
# 重置用户密码（默认 admin，交互式输入，最少 6 位）
npm run reset-admin

# 手动健康检查
wget -q --no-check-certificate -O /dev/null https://127.0.0.1/api/v1/auth/health && echo OK
```

## 十、注意事项

1. **不要用 `rm -rf current/`（带斜杠）** —— 会顺着软链删光目标版本目录。只删软链用 `rm current`。
2. **升级会全量替换 `releases/<版本>/`**，所以运维脚本统一放在根目录 `scripts/`，不放进 release。
3. **升级会短暂停服**（整个升级过程服务不可用），建议在业务低峰执行。
4. **升级包必须包含** `node_modules` 和 `ecosystem.config.js`（服务端不执行 `npm install`）。
5. **升级包不得包含** `config.json` / `pve.sqlite` / `.keys` / `cert` / `logs`（这些属于 `shared/`，打包脚本已自动排除）。
6. 数据库备份策略：升级过程中的备份 `pve.sqlite.bak.*` **成功后会删除**，仅在失败回滚时使用；回滚产生的 `pve.sqlite.pre-rollback.*` 会保留。
7. `update.json` 只认四个字段：`latestVersion`、`minVersion`、`packageUrl`、`packageSha256`。
8. 升级源固定为 `https://r2.opendesk.top/update.json`，包地址由其中的 `packageUrl` 决定。
