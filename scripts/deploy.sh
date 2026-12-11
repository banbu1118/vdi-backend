#!/usr/bin/env bash
# One-command deploy: download update.json + update.tar.gz from the official
# R2 bucket, verify sha256, unpack into releases/<version>, atomically switch
# the `current` symlink, reload pm2, and auto-rollback on health-check failure.
#
# Hard constraints honoured:
#   - service is stopped for the whole upgrade (no DB writes during swap)
#   - pve.sqlite is backed up before swap and restored on rollback
#   - only the URL declared in update.json is used as the package source
#   - old releases are removed only after a successful deploy
set -euo pipefail

APP_BASE="/root/opendesk-project"
RELEASES_DIR="$APP_BASE/releases"
SHARED_DIR="$APP_BASE/shared"
CURRENT_LINK="$APP_BASE/current"
ECOSYSTEM="$CURRENT_LINK/ecosystem.config.js"
# all download/extract work files live here (override with APP_TMP_DIR)
TMP_DIR="${APP_TMP_DIR:-$APP_BASE/tmp}"

UPDATE_JSON_URL="https://r2.banbu1118.xyz/update.json"
KEEP_RELEASES=5
HEALTH_URL="https://127.0.0.1/api/v1/auth/health"
HEALTH_RETRIES=20          # 20 * 3s = 60s
HEALTH_INTERVAL=3

log() { echo "[deploy] $*"; }
err() { echo "[deploy] ERROR: $*" >&2; }

# --- helpers ---
json_field() { node --input-type=module -e "import {readFileSync} from 'node:fs';const d=JSON.parse(readFileSync('$1','utf8'));process.stdout.write(String(d.$2||''))"; }

version_lt() {
  # returns 0 (true) if $1 < $2 using version sort
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" = "$1" ]
}

switch_current() {
  # atomic symlink swap: create temp link then mv -T over the target
  local target="$1"
  ln -s "$target" "$CURRENT_LINK.new"
  mv -Tf "$CURRENT_LINK.new" "$CURRENT_LINK"
}

rollback() {
  local prev="$1"
  local db_backup="$2"
  err "Deploy failed, rolling back to $prev ..."
  if [ -n "$prev" ]; then
    switch_current "releases/$prev"
  fi
  pm2 delete vdi 2>/dev/null || true
  pm2 start "$ECOSYSTEM" 2>/dev/null || true
  if [ -n "$db_backup" ] && [ -f "$db_backup" ]; then
    log "Restoring database backup ..."
    cp -f "$db_backup" "$SHARED_DIR/pve.sqlite"
  fi
  err "Rollback complete. The previous version is running again."
  exit 1
}

cleanup_old_releases() {
  local cur_ver
  cur_ver="$(basename "$(readlink "$CURRENT_LINK")")"
  ls -1 "$RELEASES_DIR" | sort -rV | tail -n +$((KEEP_RELEASES + 1)) | while read -r old; do
    if [ "$old" != "$cur_ver" ] && [ -d "$RELEASES_DIR/$old" ]; then
      log "Removing old release: $old"
      rm -rf "$RELEASES_DIR/$old"
    fi
  done
}

# --- main ---
cd "$APP_BASE"
mkdir -p "$TMP_DIR"

if [ ! -L "$CURRENT_LINK" ] || [ ! -d "$CURRENT_LINK/" ]; then
  err "'current' symlink is missing or dangling (target release not found)."
  err "Recover with: npm run rollback -- <version>   (see: npm run rollback)"
  exit 1
fi

PREV_RELEASE="$(basename "$(readlink "$CURRENT_LINK")")"
log "Current release: $PREV_RELEASE"

# 1. fetch update.json
log "Fetching $UPDATE_JSON_URL ..."
TMP_UPDATE="$(mktemp -p "$TMP_DIR" update-json.XXXXXX)"
trap 'rm -f "$TMP_UPDATE" "${TMP_PKG:-}"; rm -rf "${TMP_EXTRACT:-}"' EXIT
wget -q --timeout=30 -O "$TMP_UPDATE" "$UPDATE_JSON_URL"

LATEST="$(json_field "$TMP_UPDATE" latestVersion)"
MIN_VER="$(json_field "$TMP_UPDATE" minVersion)"
PKG_URL="$(json_field "$TMP_UPDATE" packageUrl)"
PKG_SHA="$(json_field "$TMP_UPDATE" packageSha256)"

for v in LATEST MIN_VER PKG_URL PKG_SHA; do
  [ -n "${!v}" ] || { err "update.json missing field: $v"; exit 1; }
done

CUR_VER="$(node --input-type=module -e "import {readFileSync} from 'node:fs';process.stdout.write(JSON.parse(readFileSync('$CURRENT_LINK/package.json','utf8')).version)")"
log "Remote latest=$LATEST  min=$MIN_VER  local=$CUR_VER"

# 2. version checks
if [ "$CUR_VER" = "$LATEST" ]; then
  log "Already at the latest version ($CUR_VER). Nothing to do."
  exit 0
fi
if version_lt "$CUR_VER" "$MIN_VER"; then
  err "Local version $CUR_VER is below the minimum supported version $MIN_VER. Cannot upgrade."
  exit 1
fi

NEW_RELEASE="$RELEASES_DIR/$LATEST"

# 3. stop service (no DB writes during the upgrade)
log "Stopping service ..."
pm2 delete vdi 2>/dev/null || true

# 4. backup database
DB_BACKUP="$SHARED_DIR/pve.sqlite.bak.$(date +%Y%m%d%H%M%S)"
if [ -f "$SHARED_DIR/pve.sqlite" ]; then
  log "Backing up database -> $(basename "$DB_BACKUP")"
  cp -f "$SHARED_DIR/pve.sqlite" "$DB_BACKUP"
fi

# 5. download package & verify sha256
log "Downloading package from $PKG_URL ..."
TMP_PKG="$(mktemp -p "$TMP_DIR" --suffix=.tar.gz package.XXXXXX)"
wget -q --timeout=300 -O "$TMP_PKG" "$PKG_URL"

log "Verifying sha256 ..."
ACTUAL_SHA="$(sha256sum "$TMP_PKG" | awk '{print $1}')"
if [ "$ACTUAL_SHA" != "$PKG_SHA" ]; then
  err "sha256 mismatch (expected $PKG_SHA, got $ACTUAL_SHA). Aborting."
  rollback "$PREV_RELEASE" "$DB_BACKUP"
fi

# 6. extract & normalise layout
TMP_EXTRACT="$(mktemp -d -p "$TMP_DIR" extract.XXXXXX)"
log "Extracting ..."
tar -xzf "$TMP_PKG" -C "$TMP_EXTRACT"

SRC="$TMP_EXTRACT"
if [ ! -f "$SRC/package.json" ]; then
  SUB="$(find "$TMP_EXTRACT" -maxdepth 1 -mindepth 1 -type d -print -quit)"
  if [ -n "$SUB" ] && [ -f "$SUB/package.json" ]; then
    SRC="$SUB"
  else
    err "Cannot find package.json in the extracted archive."
    rollback "$PREV_RELEASE" "$DB_BACKUP"
  fi
fi

for needed in package.json src node_modules ecosystem.config.js; do
  [ -e "$SRC/$needed" ] || { err "Archive is missing: $needed"; rollback "$PREV_RELEASE" "$DB_BACKUP"; }
done

log "Staging release $LATEST ..."
# 只有确认解压包完整后才清理同名旧目录，避免下载/校验失败时把现役版本删掉
rm -rf "$NEW_RELEASE"
mkdir -p "$NEW_RELEASE"
mv "$SRC"/* "$NEW_RELEASE"/ 2>/dev/null || cp -a "$SRC"/. "$NEW_RELEASE"/

# 7. atomically switch current
log "Switching current -> releases/$LATEST"
switch_current "releases/$LATEST"

# 8. start service
log "Starting service ..."
if ! pm2 start "$ECOSYSTEM"; then
  err "pm2 start failed."
  rollback "$PREV_RELEASE" "$DB_BACKUP"
fi
pm2 save 2>/dev/null || true

# 9. health check
log "Waiting for health check (max $((HEALTH_RETRIES * HEALTH_INTERVAL))s) ..."
up=0
for _ in $(seq 1 "$HEALTH_RETRIES"); do
  if wget -q --timeout=3 --no-check-certificate -O /dev/null "$HEALTH_URL" 2>/dev/null; then
    up=1; break
  fi
  sleep "$HEALTH_INTERVAL"
done

if [ "$up" -ne 1 ]; then
  err "Health check failed."
  rollback "$PREV_RELEASE" "$DB_BACKUP"
fi

# 10. success: clean up
log "Deploy succeeded. Cleaning up ..."
cleanup_old_releases
rm -f "$DB_BACKUP"
pm2 save 2>/dev/null || true
log "Done. current -> releases/$LATEST"
