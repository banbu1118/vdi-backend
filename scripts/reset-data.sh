#!/usr/bin/env bash
# scripts/reset-data.sh — 数据初始化：清空业务数据，恢复出厂配置
#
# 用法:
#   npm run reset-data              # 交互确认后执行
#   npm run reset-data -- --force   # 跳过确认（自动化场景）
#   npm run reset-data -- --help
#
# 动作:
#   1. 停止服务（pm2 stop vdi）
#   2. 删除 shared/pve.sqlite（含 -wal / -shm）
#   3. 删除 shared/tasks.json
#   4. 删除 shared/config.json
#   5. 用 shared/config-init.json 生成新的 config.json（原子替换）
#
# 执行后服务保持停止状态，不会自动重启（需手动 pm2 start）。
# 注意: 此操作不可撤销，执行前务必确认。
set -euo pipefail

APP_BASE="/root/opendesk-project"
SHARED_DIR="$APP_BASE/shared"
CURRENT_LINK="$APP_BASE/current"
ECOSYSTEM="$CURRENT_LINK/ecosystem.config.js"

DB_FILE="$SHARED_DIR/pve.sqlite"
TASKS_FILE="$SHARED_DIR/tasks.json"
CONFIG_FILE="$SHARED_DIR/config.json"

log() { echo "[reset-data] $*"; }
die() { echo "[reset-data] ERROR: $*" >&2; exit 1; }

FORCE=0
for arg in "$@"; do
  case "$arg" in
    -f|--force) FORCE=1 ;;
    -h|--help)  sed -n '2,17p' "$0"; exit 0 ;;
    *) die "unknown argument: $arg (use --force or --help)" ;;
  esac
done

# 初始化模板
INIT_FILE="$SHARED_DIR/config-init.json"
[ -f "$INIT_FILE" ] || die "config template not found: $INIT_FILE"

[ -d "$CURRENT_LINK/" ] || die "current release not found: $CURRENT_LINK"
[ -f "$ECOSYSTEM" ] || die "ecosystem config not found: $ECOSYSTEM"

log "Target directory: $SHARED_DIR"
for f in "$DB_FILE" "$TASKS_FILE" "$CONFIG_FILE"; do
  if [ -e "$f" ]; then
    log "  delete: $(basename "$f")"
  else
    log "  skip (not found): $(basename "$f")"
  fi
done
log "  create: config.json  <-  $(basename "$INIT_FILE")"
log "The service (vdi) will be stopped and data wiped. It will NOT be restarted."
log "THIS CANNOT BE UNDONE."

if [ "$FORCE" -ne 1 ]; then
  printf '[reset-data] Type "yes" to continue: '
  read -r answer || answer=""
  [ "$answer" = "yes" ] || die "aborted by user"
fi

# 1. stop service (release the sqlite file handle)
log "Stopping service ..."
pm2 stop vdi >/dev/null 2>&1 || true

# 2. remove business data
for f in "$DB_FILE" "$DB_FILE-wal" "$DB_FILE-shm" "$TASKS_FILE" "$CONFIG_FILE"; do
  if [ -e "$f" ]; then
    rm -f "$f"
    log "Removed $(basename "$f")"
  fi
done

# 3. recreate config.json from template (atomic: temp file + rename)
EFFECTIVE_INIT="$INIT_FILE"
if [ "$EFFECTIVE_INIT" = "$CONFIG_FILE" ]; then
  die "template and target are the same file: $CONFIG_FILE"
fi
cp -f "$EFFECTIVE_INIT" "$CONFIG_FILE.tmp"
chmod 600 "$CONFIG_FILE.tmp"
mv -f "$CONFIG_FILE.tmp" "$CONFIG_FILE"
log "Created config.json from $(basename "$EFFECTIVE_INIT")"

log "Done. Data wiped. Service is stopped and was NOT restarted."
log "Start it manually when ready: pm2 start $ECOSYSTEM"
exit 0
