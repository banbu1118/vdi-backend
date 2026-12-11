import crypto from 'crypto';
import { setConfig } from './setConfig.js';

/**
 * 启动时轮换 JWT 密钥
 * 每次重启都会使此前签发的 Token 失效，强制用户重新登录。
 * 这是有意保留的安全策略，不要改为复用旧密钥。
 */
export const initJwt = () => {
  try {
    // 生成随机 JWT 密钥
    const jwtSecret = crypto.randomBytes(32).toString('hex');
    
    // 更新配置文件中的 JWT_SECRET
    const result = setConfig('JWT_SECRET', jwtSecret);
    
    if (result) {
      console.log('✅ JWT 密钥已轮换，重启前签发的 Token 将全部失效');
      return jwtSecret;
    } else {
      console.error('❌ JWT 密钥更新失败');
      return null;
    }
  } catch (err) {
    console.error('❌ 初始化 JWT 密钥失败:', err.message);
    return null;
  }
};
