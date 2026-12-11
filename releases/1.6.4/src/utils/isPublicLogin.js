// isPublicLogin.js - 判断用户是否为公网登录（同时支持 IPv4 / IPv6）
import net from 'net';

/**
 * 判断 IPv4 地址是否为私有网段
 */
const isPrivateV4 = (ip) => {
  const [a, b] = ip.split('.').map(Number);

  // 10.0.0.0 – 10.255.255.255
  if (a === 10) return true;

  // 172.16.0.0 – 172.31.255.255
  if (a === 172 && b >= 16 && b <= 31) return true;

  // 192.168.0.0 – 192.168.255.255
  if (a === 192 && b === 168) return true;

  return false;
};

/**
 * 判断 IPv6 地址是否为私有 / 回环 / 链路本地
 * 覆盖：::1（回环）、fe80::/10（链路本地）、fc00::/7（唯一本地 ULA）
 */
const isPrivateV6 = (ip) => {
  // 回环地址（完整写法与简写）
  if (ip === '::1' || ip === '0:0:0:0:0:0:0:1') return true;

  const lower = ip.toLowerCase();

  // fe80::/10 链路本地地址
  if (lower.startsWith('fe80:')) return true;

  // fc00::/7 唯一本地地址（ULA）
  const firstWord = parseInt(lower.split(':')[0], 16);
  if (!Number.isNaN(firstWord) && (firstWord & 0xfe00) === 0xfc00) return true;

  return false;
};

/**
 * 判断登录 IP 是否来自公网
 * @param {string} login_ip - 客户端 IP（可含 IPv4 / IPv6）
 * @returns {boolean} true = 公网，false = 内网
 */
export const isPublicLogin = (login_ip) => {
  if (!login_ip) return true;

  // IPv4-mapped IPv6：剥掉 ::ffff: 前缀走 IPv4 逻辑
  if (login_ip.startsWith('::ffff:')) {
    login_ip = login_ip.slice(7);
  }

  const family = net.isIP(login_ip);
  if (family === 4) return !isPrivateV4(login_ip);
  if (family === 6) return !isPrivateV6(login_ip);

  // 非法 IP 一律视为公网（fail-safe，不绕过权限）
  return true;
};

export default isPublicLogin;
