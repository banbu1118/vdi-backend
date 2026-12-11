import { Sequelize } from 'sequelize';
import { getConfig } from '../utils/getConfig.js';
import { dbPath } from './paths.js';

export const sequelize = new Sequelize({
  dialect: 'sqlite',
  // 允许通过环境变量覆盖数据库路径（主要用于隔离测试/运维指定），未设置时走配置文件默认值
  storage: process.env.DB_PATH || getConfig('DB_PATH') || dbPath,
  logging: false
});

export const connectDB = async () => {
  try {
    await sequelize.authenticate();
    console.log('✅ SQLite3 数据库连接成功');
  } catch (err) {
    console.error('❌ 数据库连接失败:', err);
  }
};
