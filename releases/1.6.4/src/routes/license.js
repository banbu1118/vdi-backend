import express from 'express';
import { getLicenseStatus, getRequestCode, activateLicense } from '../controllers/licenseController.js';
import { auth, authorize } from '../middleware/auth.js';

const router = express.Router();

// 授权模块仅管理员可操作
router.use(auth);
router.use(authorize('admin'));

// 获取授权状态
router.get('/status', getLicenseStatus);

// 获取申请码
router.get('/request-code', getRequestCode);

// 激活授权
router.post('/activate', activateLicense);

export default router;
