import fs from 'fs';
import { encryptSecret } from './crypto.js';
import { configPath } from '../config/paths.js';

// 需要加密落盘的敏感字段
const SENSITIVE_KEYS = ['PVE_PASSWORD', 'JWT_SECRET', 'OIDC_ADMIN_PASSWORD', 'OIDC_CLIENT_SECRET', 'guacamole_SECRET'];

// 同目录临时文件 + 原子重命名，避免写入中断留下半截配置
export const writeConfigAtomic = (config) => {
  const tempPath = `${configPath}.${process.pid}.tmp`;

  try {
    fs.writeFileSync(tempPath, JSON.stringify(config, null, 2), {
      encoding: 'utf8',
      mode: 0o600
    });
    fs.renameSync(tempPath, configPath);
  } catch (err) {
    try {
      fs.unlinkSync(tempPath);
    } catch (e) {
      // 临时文件不存在或清理失败，不影响原始错误
    }
    throw err;
  }
};

/**
 * 更新配置（每次只更新一个字段）
 * @param {string} key - 支持 a.b.c
 * @param {*} value - 要设置的值
 */
export const setConfig = (key, value) => {
  try {
    // 1️⃣ 读取最新配置
    const raw = fs.readFileSync(configPath, 'utf8');
    const config = JSON.parse(raw);

    // 2️⃣ 拆分 key
    const keys = key.split('.');
    let obj = config;

    // 3️⃣ 找到最后一层
    for (let i = 0; i < keys.length - 1; i++) {
      const k = keys[i];

      // 如果不存在，就创建对象
      if (!obj[k] || typeof obj[k] !== 'object') {
        obj[k] = {};
      }

      obj = obj[k];
    }

    // 4️⃣ 设置值（敏感字段加密后落盘）
    const finalKey = keys.join('.');
    obj[keys[keys.length - 1]] = SENSITIVE_KEYS.includes(finalKey) ? encryptSecret(value) : value;

    // 5️⃣ 原子写回文件，临时文件权限为 600
    writeConfigAtomic(config);

    return true;
  } catch (err) {
    console.error('[config] 更新配置失败:', err.message);
    return false;
  }
};