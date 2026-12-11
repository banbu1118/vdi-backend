import fs from "fs/promises";
import { randomUUID } from "crypto";
import { taskFile } from "../config/paths.js";

const TASK_FILE = taskFile;

// 任务文件锁：串行化完整的读取、修改、写入过程，避免过期快照互相覆盖
let taskLock = Promise.resolve();
const withTaskLock = (fn) => {
  const result = taskLock.then(fn, fn);
  taskLock = result.catch(() => {});
  return result;
};

// 初始化
const initCache = async () => {
  try {
    await fs.access(TASK_FILE);
  } catch {
    await fs.writeFile(TASK_FILE, JSON.stringify([]));
  }
};

const readTasks = async () => {
  try {
    const content = await fs.readFile(TASK_FILE, "utf-8");
    if (!content.trim()) return [];  // 空文件直接返回空数组
    return JSON.parse(content);
  } catch (err) {
    console.warn("tasks.json 读取失败，重置为空列表:", err.message);
    await fs.writeFile(TASK_FILE, JSON.stringify([])); // 修复文件
    return [];
  }
};


// 仅在持有 taskLock 时调用
const writeTasks = async (data) => {
  await fs.writeFile(TASK_FILE, JSON.stringify(data, null, 2));
};

await initCache();

// ---------------- API ----------------

export const createTask = async (type, payload = {}) => {
  return withTaskLock(async () => {
    const tasks = await readTasks();

    const task = {
      id: randomUUID(),
      type,
      status: "running",
      payload,
      message: "",
      createTime: new Date().toISOString(),
      updateTime: new Date().toISOString(),
    };

    tasks.push(task);
    await writeTasks(tasks);

    return task;
  });
};

export const updateTask = async (id, status, message = "") => {
  return withTaskLock(async () => {
    const tasks = await readTasks();
    const task = tasks.find((t) => t.id === id);

    if (!task) throw new Error("Task not found");

    task.status = status;
    task.message = message;
    task.updateTime = new Date().toISOString();

    await writeTasks(tasks);
    return task;
  });
};

export const getTasks = async () => withTaskLock(readTasks);

export const getTask = async (id) => {
  return withTaskLock(async () => {
    const tasks = await readTasks();
    return tasks.find((t) => t.id === id) ?? null;
  });
};


// 清理 7 天前已成功的任务
export const cleanupSuccessTasks7Days = async () => {
  return withTaskLock(async () => {
    const tasks = await readTasks();

    const now = Date.now();
    const sevenDays = 7 * 24 * 60 * 60 * 1000; // 7 天

    const filtered = tasks.filter((t) => {
      if (t.status !== "success") return true;

      const updateTime = new Date(t.updateTime).getTime();
      return now - updateTime < sevenDays; // 保留未超过7天的 success 任务
    });

    await writeTasks(filtered);

    return {
      before: tasks.length,
      after: filtered.length,
      removed: tasks.length - filtered.length,
    };
  });
};
