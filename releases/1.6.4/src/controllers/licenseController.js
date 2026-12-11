import { setConfig } from '../utils/setConfig.js';
import { runLicenseClient, pickLicense, getStoredLicenseStatus } from '../utils/licenseClient.js';

// 授权码在 config.json 中的字段名
const LICENSE_KEY_FIELD = 'lic-key';

// GET /api/v1/license/status 获取授权状态
export const getLicenseStatus = async (req, res) => {
  try {
    const license = await getStoredLicenseStatus();
    return res.json({
      code: 0,
      message: license.authorized ? '已授权' : '未授权',
      data: license
    });
  } catch (err) {
    console.error('[license] 获取授权状态失败:', err.message);
    return res.status(500).json({ code: 500, message: '获取授权状态失败', error: err.message });
  }
};

// GET /api/v1/license/request-code 获取申请码
export const getRequestCode = async (req, res) => {
  try {
    const result = await runLicenseClient();

    if (!result?.requestCode) {
      return res.status(500).json({
        code: 500,
        message: '获取申请码失败',
        error: result?.error?.message || '授权工具未返回申请码'
      });
    }

    return res.json({
      code: 0,
      message: '获取申请码成功',
      data: {
        requestCode: result.requestCode,
        deviceId: result.deviceId || null,
        fp: result.fp || null,
        iid: result.iid || null
      }
    });
  } catch (err) {
    console.error('[license] 获取申请码失败:', err.message);
    return res.status(500).json({ code: 500, message: '获取申请码失败', error: err.message });
  }
};

// POST /api/v1/license/activate 激活授权
export const activateLicense = async (req, res) => {
  try {
    const raw = req.body?.licenseKey ?? req.body?.key ?? req.body?.lic ?? '';
    const licenseKey = typeof raw === 'string' ? raw.trim() : '';

    if (!licenseKey) {
      return res.status(400).json({ code: 400, message: '授权码不能为空' });
    }

    const result = await runLicenseClient(licenseKey);
    const license = pickLicense(result);

    if (!license.authorized) {
      return res.status(400).json({ code: 400, message: '授权失败', data: license });
    }

    // 激活成功后持久化授权码，供后续状态查询与重启后复用
    if (!setConfig(LICENSE_KEY_FIELD, licenseKey)) {
      return res.status(500).json({ code: 500, message: '授权成功但保存授权码失败', data: license });
    }

    return res.json({ code: 0, message: '授权成功', data: license });
  } catch (err) {
    console.error('[license] 激活失败:', err.message);
    return res.status(500).json({ code: 500, message: '激活失败', error: err.message });
  }
};
