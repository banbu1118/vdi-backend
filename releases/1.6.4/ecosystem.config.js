// PM2 进程配置（ESM 具名导出）
// 说明：pm2 内部用 require() 加载 ecosystem 文件。在 Node 22+ 中 require(esm)
// 返回模块命名空间，具名导出 apps 会作为命名空间的直接属性，pm2 取 config.apps
// 即可拿到；若用 export default 则会被包在 .default 下导致 pm2 取不到 apps。
// cwd 指向 current 软链（= 当前生效的 release），APP_SHARED 指向跨版本共享的数据目录。
// 启动：pm2 start /root/opendesk-project/current/ecosystem.config.js
export const apps = [
  {
    name: 'vdi',
    script: 'src/index.js',
    cwd: '/root/opendesk-project/current',
    instances: 1,
    exec_mode: 'fork',
    autorestart: true,
    env: {
      NODE_ENV: 'production',
      APP_SHARED: '/root/opendesk-project/shared'
    }
  }
];
