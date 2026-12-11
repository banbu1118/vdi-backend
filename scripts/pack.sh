#!/usr/bin/env bash
# scripts/pack.sh — 一键打包新版本，生成 update.json + update.tar.gz
#
# 用法:
#   npm run pack                              # 打当前 package.json 里的版本
#   npm run pack -- --bump patch              # 先把版本号 +0.0.1 再打包
#   npm run pack -- --bump minor              # +0.1.0
#   npm run pack -- --bump major              # +1.0.0
#   npm run pack -- --min-version 1.6.0       # 指定可升级的最低版本
#   npm run pack -- --package-url https://r2.banbu1118.xyz/update.tar.gz
#   npm run pack -- --output /tmp/out         # 指定输出目录
#
# 生成的两个文件:
#   <output>/update.json     {latestVersion, minVersion, packageUrl, packageSha256}
#   <output>/update.tar.gz   完整 release（含 node_modules，不含 shared 数据）
#
# 约束: tarball 必须含 node_modules（部署端不 npm install）；只走白名单，
#       不会把 config.json / pve.sqlite / .keys / cert / logs 带进包。
set -euo pipefail

# --- 定位源码根：脚本所在目录的上一级 ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# --- 可配置项（环境变量优先，命令行参数覆盖）---
PACKAGE_URL="${PACKAGE_URL:-https://r2.banbu1118.xyz/update.tar.gz}"
MIN_VERSION="${MIN_VERSION:-0.0.0}"
OUTPUT_DIR="${OUTPUT_DIR:-$SRC_DIR/pack-output}"
BUMP="${BUMP:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --bump)         BUMP="$2"; shift 2 ;;
    --min-version)  MIN_VERSION="$2"; shift 2 ;;
    --package-url)  PACKAGE_URL="$2"; shift 2 ;;
    --output)       OUTPUT_DIR="$2"; shift 2 ;;
    --src)          SRC_DIR="$(cd "$2" && pwd)"; shift 2 ;;
    -h|--help)      sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "[pack] ERROR: unknown argument: $1" >&2; exit 1 ;;
  esac
done

log() { echo "[pack] $*"; }
err() { echo "[pack] ERROR: $*" >&2; }

cd "$SRC_DIR"

# --- 可选：递增版本号（同步 package.json 与 package-lock.json）---
if [ -n "$BUMP" ]; then
  case "$BUMP" in
    patch|minor|major) ;;
    *) err "--bump must be patch|minor|major (got: $BUMP)"; exit 1 ;;
  esac
  log "Bumping version ($BUMP) ..."
  BUMP="$BUMP" node --input-type=module -e '
    import {readFileSync, writeFileSync} from "node:fs";
    const bump = process.env.BUMP;
    const inc = (v) => {
      const m = /^(\d+)\.(\d+)\.(\d+)(.*)$/.exec(v);
      if (!m) throw new Error("bad version: " + v);
      let [a, b, c] = [+m[1], +m[2], +m[3]];
      if (bump === "major")      { a++; b = 0; c = 0; }
      else if (bump === "minor") { b++; c = 0; }
      else                       { c++; }
      return `${a}.${b}.${c}${m[4] || ""}`;
    };
    const p = JSON.parse(readFileSync("package.json", "utf8"));
    const old = p.version;
    p.version = inc(p.version);
    writeFileSync("package.json", JSON.stringify(p, null, 2) + "\n");
    const l = JSON.parse(readFileSync("package-lock.json", "utf8"));
    l.version = p.version;
    if (l.packages && l.packages[""]) l.packages[""].version = p.version;
    writeFileSync("package-lock.json", JSON.stringify(l, null, 2) + "\n");
    console.log(`  ${old} -> ${p.version}`);
  '
fi

# --- 读取版本号 ---
VERSION="$(node --input-type=module -e "import {readFileSync} from 'node:fs';process.stdout.write(JSON.parse(readFileSync('package.json','utf8')).version)")"
[ -n "$VERSION" ] || { err "Cannot read version from package.json"; exit 1; }
log "Version: $VERSION"

# --- 校验必需项存在 ---
REQUIRED=(package.json src dist node_modules ecosystem.config.js scripts/reset-admin.js)
for item in "${REQUIRED[@]}"; do
  [ -e "$item" ] || { err "Missing required item: $item (run in the release root)"; exit 1; }
done

# --- 准备输出目录与临时 stage ---
rm -rf "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

log "Staging files (whitelist) ..."
mkdir -p "$STAGE/scripts"
cp -a package.json package-lock.json ecosystem.config.js "$STAGE"/
cp -a src dist node_modules "$STAGE"/
cp -a scripts/reset-admin.js "$STAGE/scripts/"

# --- 打 tar 包：文件位于 tar 根目录（deploy.sh 兼容此布局）---
TARBALL="$OUTPUT_DIR/update.tar.gz"
log "Creating update.tar.gz ..."
tar -czf "$TARBALL" -C "$STAGE" .

# --- 计算 sha256 ---
SHA="$(sha256sum "$TARBALL" | awk '{print $1}')"
log "sha256: $SHA"

# --- 生成 update.json（仅四个字段）---
UPDATE_JSON="$OUTPUT_DIR/update.json"
log "Writing update.json ..."
VERSION="$VERSION" MIN_VERSION="$MIN_VERSION" PACKAGE_URL="$PACKAGE_URL" \
SHA="$SHA" UPDATE_JSON="$UPDATE_JSON" node --input-type=module -e '
  import {writeFileSync} from "node:fs";
  const {VERSION, MIN_VERSION, PACKAGE_URL, SHA, UPDATE_JSON} = process.env;
  const obj = {
    latestVersion: VERSION,
    minVersion: MIN_VERSION,
    packageUrl: PACKAGE_URL,
    packageSha256: SHA
  };
  writeFileSync(UPDATE_JSON, JSON.stringify(obj, null, 2) + "\n");
'

# --- 校验 update.json 四字段齐全（与 deploy.sh 同款解析）---
log "Verifying update.json ..."
UPDATE_JSON="$UPDATE_JSON" node --input-type=module -e '
  import {readFileSync} from "node:fs";
  const d = JSON.parse(readFileSync(process.env.UPDATE_JSON, "utf8"));
  for (const k of ["latestVersion", "minVersion", "packageUrl", "packageSha256"]) {
    if (!d[k]) { console.error("  missing field:", k); process.exit(1); }
  }
  console.log("  fields OK ->", JSON.stringify(d));
' 2>&1 | grep -v "libselinux"

# --- 摘要 ---
SIZE="$(du -h "$TARBALL" | cut -f1)"
log "Done."
log "  version      : $VERSION"
log "  output dir   : $OUTPUT_DIR"
log "  update.json  : $UPDATE_JSON"
log "  update.tar.gz: $TARBALL ($SIZE)"
log "  sha256       : $SHA"
echo
log "Next: upload these two files to R2 (fixed paths):"
log "  $UPDATE_JSON   ->  https://r2.banbu1118.xyz/update.json"
log "  $TARBALL       ->  $PACKAGE_URL"
