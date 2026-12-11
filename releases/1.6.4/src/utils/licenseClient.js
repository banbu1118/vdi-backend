import { execFile } from 'child_process';
import fs from 'fs';
import path from 'path';
import { SHARED_DIR } from '../config/paths.js';
import { getConfig } from './getConfig.js';

// 授权工具固定放在 shared/，随共享数据持久化，升级不覆盖
const CLIENT_PATH = path.join(SHARED_DIR, 'lic-client');
const DATA_DIR = SHARED_DIR;
const TIMEOUT_MS = 10000;
const MAX_BUFFER = 1024 * 1024;

// lic-client 会读写数据目录下的 install.id / license.lic，
// 用 Promise 队列串行化调用，避免并发激活/查询互相覆盖。
let queue = Promise.resolve();

const runExclusive = (task) => {
  const result = queue.then(task, task);
  queue = result.then(() => undefined, () => undefined);
  return result;
};

const runClient = (args) => new Promise((resolve, reject) => {
  if (!fs.existsSync(CLIENT_PATH)) {
    return reject(new Error(`授权工具不存在: ${CLIENT_PATH}`));
  }

  // 使用参数数组调用，杜绝命令注入；--data 显式指定 shared 目录
  execFile(CLIENT_PATH, [...args, '--data', DATA_DIR, '--json'], {
    cwd: DATA_DIR,
    timeout: TIMEOUT_MS,
    maxBuffer: MAX_BUFFER,
    windowsHide: true
  }, (error, stdout, stderr) => {
    // 注意：激活码无效时 lic-client 也会返回非 0 退出码，但 stdout 仍是合法 JSON，
    // 因此以能否解析 JSON 作为成功依据，而不是退出码。
    const output = (stdout || '').trim();
    if (!output) {
      const reason = error?.killed
        ? '授权工具执行超时'
        : (stderr || '').trim() || error?.message || '授权工具无输出';
      return reject(new Error(reason));
    }

    try {
      resolve(JSON.parse(output));
    } catch {
      reject(new Error('授权工具返回了非法 JSON'));
    }
  });
});

/**
 * 执行授权工具
 * @param {string} [licenseKey] 可选。传入时执行激活校验，不传时仅查询状态/生成申请码
 * @returns {Promise<object>} lic-client 的 JSON 输出
 */
export const runLicenseClient = (licenseKey) => runExclusive(() =>
  runClient(licenseKey ? ['--lic', licenseKey] : [])
);

// 只向前端/业务层透出展示需要的字段
export const pickLicense = (result) => {
  const license = result?.license || {};
  return {
    authorized: license.authorized === true,
    edition: license.edition || 'community',
    maxUsers: license.maxUsers ?? 0,
    customer: license.customer || null,
    lid: license.lid || null,
    error: result?.error || license.error || null
  };
};

/**
 * 读取 config.json 中已保存的授权码并校验当前授权状态。
 * 未保存授权码时直接返回未授权，不调用授权工具。
 */
export const getStoredLicenseStatus = async () => {
  const stored = getConfig('lic-key');
  const licenseKey = typeof stored === 'string' ? stored.trim() : '';

  if (!licenseKey) {
    return {
      authorized: false,
      edition: 'community',
      maxUsers: 0,
      customer: null,
      lid: null,
      error: null
    };
  }

  const result = await runLicenseClient(licenseKey);
  return pickLicense(result);
};
