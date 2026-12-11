import express from 'express';
import { auth, authorize, authorizeVMOwner } from '../middleware/auth.js';
import { generateGuacamoleToken } from '../utils/guacamole.js';
import { VM } from '../models/VM.js';


const router = express.Router();

router.post('/token', auth, authorize(['admin', 'user']), authorizeVMOwner, async (req, res) => {
  try {

    const { width, height } = req.body;

    // authorizeVMOwner 已完成归属校验，并将校验过的 VM 挂载到 req.vm
    const vm = await VM.findOne({ where: { vmid: req.vm.vmid } });
    if (!vm) {
      return res.status(404).json({ code: 404, message: '虚拟机不存在' });
    }

    // 模板机不提供远程桌面连接
    if (vm.is_template === '1' || vm.is_template === 1) {
      return res.status(400).json({ code: 400, message: '虚拟机模板不支持远程连接' });
    }

    // authorize 已将数据库中的用户挂载到 req.user
    const token = generateGuacamoleToken(req.user.toJSON(), vm.toJSON(), width, height);

    res.json({
      code: 0,
      message: 'success',
      data: { token }
    });
  } catch (error) {
    console.error('获取Guacamole Token失败:', error);
    res.status(500).json({ code: 500, message: '获取Token失败', error: error.message });
  }
});

export default router;