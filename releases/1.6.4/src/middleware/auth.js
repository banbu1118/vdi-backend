import { jwtVerify, SignJWT } from 'jose';
import { User } from '../models/User.js';
import { VM } from '../models/VM.js';
import { getConfig } from '../utils/getConfig.js';

// 基础认证中间件
export async function auth(req, res, next) {
  const authHeader = req.headers['authorization'];
  if (!authHeader) return res.status(401).json({ code: 401, message: '未提供 Token' });

  const token = authHeader.split(' ')[1];
  if (!token) return res.status(401).json({ code: 401, message: 'Token 无效' });

  try {
    // 创建编码器
    const secret = new TextEncoder().encode(getConfig('JWT_SECRET'));
    
    // 验证 JWT
    const { payload } = await jwtVerify(token, secret);
    
    req.user = payload; // 在控制器中可用 req.user.role / req.user.id
    next();
  } catch (err) {
    console.error('JWT 验证错误:', err);
    const message = err.code === 'ERR_JWT_EXPIRED'
      ? 'Token 已过期，请重新登录'
      : '登录状态已失效，请重新登录';
    return res.status(401).json({ code: 401, message });
  }
}



/**
 * 角色权限 + 单点登录校验中间件
 * @param {string|array} roles 允许访问的角色，可选
 */
export function authorize(roles = []) {
  if (typeof roles === 'string') roles = [roles];

  return async (req, res, next) => {
    try {
      // JWT payload 中有 id
      const payload = req.user;
      if (!payload) {
        return res.status(401).json({ code: 401, message: '未认证' });
      }

      // 从数据库查出完整用户信息，包含 current_token 和 role
      const user = await User.findByPk(payload.id);
      if (!user) {
        return res.status(401).json({ code: 401, message: '用户不存在' });
      }

      // 禁用账号即使持有未过期 Token 也不允许继续访问
      if (user.disabled === '1') {
        return res.status(403).json({ code: 403, message: '账号已被禁用' });
      }

      // 单点登录校验
      const authHeader = req.headers.authorization;
      const token = authHeader?.split(' ')[1];
      if (!token || user.current_token !== token) {
        return res.status(403).json({ code: 403, message: '该账号已在其他设备登录，请重新登录' });
      }

      // 角色权限校验
      if (roles.length > 0 && !roles.includes(user.role)) {
        return res.status(403).json({ code: 403, message: '权限不足' });
      }

      // 将数据库里的用户挂载到 req.user
      req.user = user;
      next();
    } catch (err) {
      console.error('授权失败:', err);
      res.status(500).json({ code: 500, message: '授权中出现错误', error: err.message });
    }
  };
}


/**
 * 虚拟机归属校验中间件
 * 仅允许 admin 或 VM 的绑定者（vm.user_name === req.user.username）访问；
 * 未绑定的 VM（user_name 为 null）禁止普通用户访问。
 * 必须在 auth + authorize 之后使用（依赖 req.user 为数据库用户模型）。
 */
export async function authorizeVMOwner(req, res, next) {
  try {
    // 兼容 vmid 位于路径参数或请求体中的场景
    const vmid = req.params?.vmid ?? req.body?.vmid;
    if (!vmid || isNaN(vmid)) {
      return res.status(400).json({ code: 400, message: '无效的 vmid 参数' });
    }
    const vm = await VM.findOne({
      where: { vmid },
      attributes: ['vmid', 'user_name'],
      raw: true
    });
    if (!vm) {
      return res.status(404).json({ code: 404, message: `虚拟机 ${vmid} 不存在` });
    }
    // admin 豁免；普通用户必须是该 VM 的绑定者，未绑定（null）一律拒绝
    if (req.user.role !== 'admin' && vm.user_name !== req.user.username) {
      return res.status(403).json({ code: 403, message: '无权操作该虚拟机' });
    }
    req.vm = vm; // 挂载供后续处理器复用，避免二次查询
    next();
  } catch (err) {
    console.error('虚拟机归属校验失败:', err);
    return res.status(500).json({ code: 500, message: '归属校验出错', error: err.message });
  }
}


// 生成 JWT 令牌（如果需要）
export async function generateToken(payload, expiresIn = '24h') {
  const secret = new TextEncoder().encode(getConfig('JWT_SECRET'));
  
  return await new SignJWT(payload)
    .setProtectedHeader({ alg: 'HS256' })
    .setExpirationTime(expiresIn)
    .sign(secret);
}