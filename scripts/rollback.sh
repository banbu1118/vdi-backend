#!/usr/bin/env bash
# scripts/rollback.sh — 回滚到指定版本
#
# 用法:
#   bash scripts/rollback.sh                       # 列出所有可用版本（不做任何改动）
#   bash scripts/rollback.sh 1.6.2                 # 切到 releases/1.6.2
#   bash scripts/rollback.sh 1.6.2 --db /root/opendesk-project/shared/pve.sqlite.bak.20261126131859
#                                                  # 切版本并同时恢复该数据库备份
#
# 行为:
#   - 停服 -> 备份当前库 -> 原子切换 current 软链 -> 启动 -> 健康检查
#   - 目标版本不完整 / 启动失败 / 健康检查失败 -> 自动切回原版本并恢复数据库
#   - 不带 --db 时不动数据库（代码回滚通常不需要回滚数据）
set -euo pipefail

APP_BASE="/root/opendesk-project"
RELEASES_DIR="$APP_BASE/releases"
SHARED_DIR="$APP_BASE/shared"
CURRENT_LINK="$APP_BASE/current"
ECOSYSTEM="$CURRENT_LINK/ecosystem.config.js"
HEALTH_URL="https://127.0.0.1/api/v1/auth/health"
HEALTH_RETRIES=20          # 20 * 3s = 60s
HEALTH_INTERVAL=3

log() { echo "[rollback] $*"; }
err() { echo "[rollback] ERROR: $*" >&2; }

TARGET=""
DB_RESTORE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --db)      DB_RESTORE="$2"; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    -*)        err "unknown option: $1"; exit 1 ;;
    *)         TARGET="$1"; shift ;;
  esac
done

cd "$APP_BASE"

PREV="$(basename "$(readlink "$CURRENT_LINK" 2>/dev/null || echo '')")"

if [ -z "$TARGET" ]; then
  log "Available releases:"
  ls -1 "$RELEASES_DIR" 2>/dev/null | sort -rV | sed 's/^/  - /'
  log "Current: ${PREV:-unknown}"
  log "Usage: bash scripts/rollback.sh <version> [--db <backup-file>]"
  exit 0
fi

TARGET_DIR="$RELEASES_DIR/$TARGET"
[ -d "$TARGET_DIR" ] || { err "release not found: $TARGET_DIR"; exit 1; }
for needed in package.json src node_modules ecosystem.config.js; do
  [ -e "$TARGET_DIR/$needed" ] || { err "release $TARGET is incomplete (missing $needed)"; exit 1; }
done

if [ "$PREV" = "$TARGET" ]; then
  log "Already on $TARGET. Nothing to do."
  exit 0
fi

switch_to() {
  local ver="$1"
  ln -s "releases/$ver" "$CURRENT_LINK.new"
  mv -Tf "$CURRENT_LINK.new" "$CURRENT_LINK"
}

# --- 切换前备份当前数据库（安全副本，回滚失败时用它还原）---
DB_SAFETY=""
if [ -f "$SHARED_DIR/pve.sqlite" ]; then
  DB_SAFETY="$SHARED_DIR/pve.sqlite.pre-rollback.${PREV:-unknown}.$(date +%Y%m%d%H%M%S)"
  cp -f "$SHARED_DIR/pve.sqlite" "$DB_SAFETY"
  log "DB safety copy: $(basename "$DB_SAFETY")"
fi

# --- 停服 ---
log "Rolling back: ${PREV:-unknown} -> $TARGET"
log "Stopping service ..."
pm2 delete vdi >/dev/null 2>&1 || true

# --- 原子切换 ---
switch_to "$TARGET"
log "current -> releases/$TARGET"

# --- 可选：恢复指定数据库备份 ---
if [ -n "$DB_RESTORE" ]; then
  if [ -f "$DB_RESTORE" ]; then
    cp -f "$DB_RESTORE" "$SHARED_DIR/pve.sqlite"
    log "Database restored from $(basename "$DB_RESTORE")"
  else
    err "db backup not found: $DB_RESTORE (continuing without DB restore)"
  fi
fi

# --- 启动 + 健康检查 ---
log "Starting service ..."
if ! pm2 start "$ECOSYSTEM" >/dev/null 2>&1; then
  err "pm2 start failed, restoring previous release ${PREV:-}"
  if [ -n "$PREV" ] && [ -d "$RELEASES_DIR/$PREV" ]; then
    switch_to "$PREV"
    pm2 start "$ECOSYSTEM" >/dev/null 2>&1 || true
  fi
  exit 1
fi
pm2 save >/dev/null 2>&1 || true

log "Waiting for health check (max $((HEALTH_RETRIES * HEALTH_INTERVAL))s) ..."
up=0
for _ in $(seq 1 "$HEALTH_RETRIES"); do
  if wget -q --timeout=3 --no-check-certificate -O /dev/null "$HEALTH_URL" 2>/dev/null; then
    up=1; break
  fi
  sleep "$HEALTH_INTERVAL"
done

if [ "$up" -ne 1 ]; then
  err "Health check failed on $TARGET, restoring previous release ${PREV:-}"
  pm2 delete vdi >/dev/null 2>&1 || true
  if [ -n "$PREV" ] && [ -d "$RELEASES_DIR/$PREV" ]; then
    switch_to "$PREV"
    pm2 start "$ECOSYSTEM" >/dev/null 2>&1 || true
  fi
  if [ -n "$DB_SAFETY" ] && [ -f "$DB_SAFETY" ]; then
    cp -f "$DB_SAFETY" "$SHARED_DIR/pve.sqlite"
    log "Database restored from safety copy"
  fi
  pm2 save >/dev/null 2>&1 || true
  exit 1
fi

pm2 save >/dev/null 2>&1 || true
log "Rollback succeeded. current -> releases/$TARGET"
