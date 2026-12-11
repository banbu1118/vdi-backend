/**
 * 路径单一数据源（single source of truth）
 *
 * 两种部署模式：
 *  1. 平铺/开发模式：不设置 APP_SHARED，且 APP_ROOT/../shared 不存在
 *     → SHARED_DIR 回退为 APP_ROOT（即源码根），所有行为与改造前完全一致
 *  2. releases 模式：设置 APP_SHARED，或能被自动探测到（APP_ROOT/../shared 存在，
 *     或向上能找到同时含 releases/ 与 shared/ 的部署基座）
 *     → 运行时数据走 SHARED_DIR，源码跟随 release
 *
 * 所有需要读写运行时文件的模块都必须从这里取路径，禁止再硬编码相对路径。
 */
import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

// 向上查找最近一个包含 package.json 的目录，作为应用根（release 根 / 源码根）
function findAppRoot(start) {
  let dir = start;
  // 防止无限循环：最多向上找 20 级
  for (let i = 0; i < 20; i++) {
    if (fs.existsSync(path.join(dir, 'package.json'))) return dir;
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }
  return start;
}

/** 应用根目录：release 根（含 package.json / src / dist） */
export const APP_ROOT = process.env.APP_ROOT
  ? path.resolve(process.env.APP_ROOT)
  : findAppRoot(__dirname);

/**
 * 运行时数据目录：config.json / pve.sqlite / .keys / cert / logs / tasks.json
 * 优先级：
 *   1. 环境变量 APP_SHARED（pm2 启动时注入）
 *   2. APP_ROOT/../shared（release 与 shared 平级）
 *   3. 向上查找部署基座：同时包含 releases/ 与 shared/ 的目录
 *      （适配 current -> releases/<ver> 结构，终端直接跑脚本时无 APP_SHARED 也能定位）
 *   4. 回退 APP_ROOT（平铺/开发模式）
 */
function resolveSharedDir() {
  if (process.env.APP_SHARED) {
    return path.resolve(process.env.APP_SHARED);
  }

  const sibling = path.resolve(APP_ROOT, '..', 'shared');
  if (fs.existsSync(sibling)) {
    return sibling;
  }

  let dir = APP_ROOT;
  for (let i = 0; i < 4; i++) {
    const shared = path.join(dir, 'shared');
    const releases = path.join(dir, 'releases');
    if (fs.existsSync(shared) && fs.existsSync(releases)) {
      return shared;
    }
    const parent = path.dirname(dir);
    if (parent === dir) break;
    dir = parent;
  }

  return APP_ROOT;
}

export const SHARED_DIR = resolveSharedDir();

// —— 运行时数据路径（基于 SHARED_DIR）——
export const configPath = path.join(SHARED_DIR, 'config.json');
export const dbPath = path.join(SHARED_DIR, 'pve.sqlite');
export const masterKeyPath = path.join(SHARED_DIR, '.keys', 'master.key');
export const certDir = path.join(SHARED_DIR, 'cert');
export const logDir = path.join(SHARED_DIR, 'logs');
export const taskFile = path.join(SHARED_DIR, 'tasks.json');

// —— 随版本发布的源码/产物路径（基于 APP_ROOT）——
export const distDir = path.join(APP_ROOT, 'dist');
export const templatesDir = path.join(APP_ROOT, 'src', 'utils', 'templates');
export const packageJsonPath = path.join(APP_ROOT, 'package.json');
