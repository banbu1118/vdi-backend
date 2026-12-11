// getClientIp.js - 客户端 IP 全量采集
// 导出：
//   getClientIp(req)          → string        主 IP（向后兼容原行为）
//   getAllClientIps(req)      → object        完整 17 字段对象

import net from 'net';
import os from 'os';

/**
 * 去掉字符串首尾方括号（IPv6 字面量常见）
 */
const stripBrackets = (s) => (typeof s === 'string' ? s.replace(/^\[|\]$/g, '') : s);

/**
 * 去掉 IPv4-mapped IPv6 前缀 ::ffff:
 */
const stripMapped = (s) => (typeof s === 'string' && s.startsWith('::ffff:') ? s.slice(7) : s);

/**
 * 清理单个 IP 字符串：去空白、去方括号、去 ::ffff: 前缀
 */
const normalizeIp = (s) => {
  if (typeof s !== 'string') return '';
  return stripMapped(stripBrackets(s.trim()));
};

/**
 * 判断 normalize 后是否像个合法 IP
 */
const isValidIp = (s) => net.isIP(normalizeIp(s)) !== 0;

/**
 * 从数组中去重并保留有效 IP，返回 string[]
 */
const dedupe = (arr) => {
  const seen = new Set();
  const out = [];
  for (const item of arr) {
    if (!item) continue;
    for (const raw of String(item).split(',')) {
      const ip = normalizeIp(raw);
      if (ip && !seen.has(ip) && isValidIp(ip)) {
        seen.add(ip);
        out.push(ip);
      }
    }
  }
  return out;
};

/**
 * 解析 RFC 7239 Forwarded 头，返回对象数组
 * 示例输入: for=192.0.2.60;proto=http;by=203.0.113.43, for="[2001:db8::1]"
 * 示例输出: [{ for: '192.0.2.60', proto: 'http', by: '203.0.113.43' }, ...]
 */
const parseForwarded = (raw) => {
  if (typeof raw !== 'string' || !raw) return null;
  return raw.split(',').map((segment) => {
    const obj = {};
    for (const pair of segment.split(';')) {
      const eq = pair.indexOf('=');
      if (eq <= 0) continue;
      const key = pair.slice(0, eq).trim().toLowerCase();
      let val = pair.slice(eq + 1).trim();
      // 去掉可能的引号
      if (val.startsWith('"') && val.endsWith('"')) val = val.slice(1, -1);
      obj[key] = stripBrackets(val);
    }
    return obj;
  });
};

/**
 * 收集服务器本机网卡的所有地址
 */
const getLocalInterfaces = () => {
  const interfaces = os.networkInterfaces();
  const local_ipv4 = [];
  const local_ipv6 = [];
  const local_interfaces = {};

  for (const [name, addrs] of Object.entries(interfaces)) {
    local_interfaces[name] = [];
    for (const addr of addrs || []) {
      // 跳过 127.0.0.1 / ::1 之外的回环？保留全部更有用
      const entry = {
        address: addr.address,
        family: addr.family,     // 'IPv4' | 'IPv6'
        netmask: addr.netmask,
        mac: addr.mac,
        internal: addr.internal
      };
      local_interfaces[name].push(entry);
      if (addr.family === 'IPv4') local_ipv4.push(addr.address);
      else if (addr.family === 'IPv6') local_ipv6.push(addr.address);
    }
  }

  return { local_ipv4, local_ipv6, local_interfaces };
};

/**
 * 从所有来源中挑选"主 IP"
 * 优先级（与历史行为保持一致）：
 *   1. x-forwarded-for 第一个
 *   2. req.connection.remoteAddress
 *   3. req.socket.remoteAddress
 *   4. req.ip
 */
const pickPrimaryIp = (headers, remoteAddr, socketAddr, reqIp) => {
  // 代理头优先级
  const xff = headers['x-forwarded-for'];
  if (typeof xff === 'string' && xff.trim()) {
    const first = normalizeIp(xff.split(',')[0]);
    if (first) return first;
  }
  const candidates = [remoteAddr, socketAddr, reqIp];
  for (const c of candidates) {
    const ip = normalizeIp(c);
    if (ip) return ip;
  }
  return '';
};

/**
 * 全量采集客户端 IP 相关信息，返回 17 字段对象
 * @param {object} req - Express 请求对象
 * @returns {object} 完整 IP 信息
 */
export function getAllClientIps(req) {
  const headers = req?.headers || {};

  // --- 1. 代理头 ---
  const xff_raw = headers['x-forwarded-for'] || null;
  const x_forwarded_for_raw = typeof xff_raw === 'string' ? xff_raw : null;
  const x_forwarded_for = x_forwarded_for_raw
    ? dedupe(x_forwarded_for_raw.split(','))
    : [];

  const x_real_ip = normalizeIp(headers['x-real-ip']) || null;

  const forwarded_raw = typeof headers['forwarded'] === 'string' ? headers['forwarded'] : null;
  const forwarded = forwarded_raw ? parseForwarded(forwarded_raw) : null;

  const cf_connecting_ip = normalizeIp(headers['cf-connecting-ip']) || null;
  const true_client_ip = normalizeIp(headers['true-client-ip']) || null;
  const x_client_ip = normalizeIp(headers['x-client-ip']) || null;

  // --- 2. TCP 连接 ---
  const remote_addr = normalizeIp(req?.connection?.remoteAddress) || '';
  const remote_ip = normalizeIp(req?.socket?.remoteAddress) || '';
  const req_ip = normalizeIp(req?.ip) || '';

  // --- 3. 主 IP（与旧 getClientIp 行为一致）---
  const primary_ip = pickPrimaryIp(headers, req?.connection?.remoteAddress, req?.socket?.remoteAddress, req?.ip);

  // --- 4. 从 primary_ip 拆出 v4 / v6 ---
  let ipv4 = '';
  let ipv6 = '';
  if (primary_ip) {
    if (net.isIPv4(primary_ip)) ipv4 = primary_ip;
    else if (net.isIPv6(primary_ip)) ipv6 = primary_ip;
  }

  // --- 5. all_ips：去重汇总所有来源 ---
  const all_ips = dedupe([
    primary_ip,
    ipv4,
    ipv6,
    remote_addr,
    remote_ip,
    req_ip,
    ...x_forwarded_for,
    x_real_ip,
    // Forwarded 里每个 for=
    ...(forwarded ? forwarded.map((f) => f.for).filter(Boolean) : []),
    cf_connecting_ip,
    true_client_ip,
    x_client_ip
  ]);

  // --- 6. 服务器本机网卡 ---
  const { local_ipv4, local_ipv6, local_interfaces } = getLocalInterfaces();

  return {
    // 主 IP（向后兼容 getClientIp）
    primary_ip,
    ipv4,
    ipv6,

    // TCP 远端
    remote_addr,
    remote_ip,

    // 代理头原始值
    x_forwarded_for_raw,
    x_forwarded_for,
    x_real_ip,
    forwarded_raw,
    forwarded,
    cf_connecting_ip,
    true_client_ip,
    x_client_ip,

    // 汇总
    all_ips,

    // 服务器本机
    local_ipv4,
    local_ipv6,
    local_interfaces
  };
}

/**
 * 获取客户端主 IP（向后兼容原行为）
 * 等价于 getAllClientIps(req).primary_ip
 * @param {object} req - Express 请求对象
 * @returns {string} 客户端主 IP
 */
export function getClientIp(req) {
  return getAllClientIps(req).primary_ip;
}

export default getClientIp;
