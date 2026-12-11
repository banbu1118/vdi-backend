import { pveRequest } from '../config/pveClient.js';
import { fetchNode } from '../services/pveService.js';
import { vmType } from './vmtype.js';
import fs from 'fs';
import path from 'path';
import { templatesDir } from '../config/paths.js';

/** pveRequest 失败时返回 error 对象而不抛错，这里统一转成异常 */
const ensurePveOk = (result, action) => {
    if (result?.error) {
        throw new Error(`${action}: ${result.details || result.message || result.error}`);
    }
    return result;
};

let cachedNode = null;
const getNode = async () => {
    if (cachedNode) return cachedNode;
    cachedNode = await fetchNode();
    return cachedNode;
};

/** 等待 VM 运行 */
async function waitForVmRunning(vmid, timeout = 180000) {
    const NODE = await getNode();
    const start = Date.now();
    while (Date.now() - start < timeout) {
        try {
            const res = await pveRequest('get', `/nodes/${NODE}/qemu/${vmid}/status/current`);
            if (res?.data?.qmpstatus === 'running') return true;
        } catch { }
        await new Promise(r => setTimeout(r, 5000));
    }
    throw new Error('VM did not reach running state in time');
}

/** 通用等待 Guest Agent 就绪函数 */
async function waitForAgentReady(vmid, isWindows = false, timeout = 180000) {
    const NODE = await getNode();
    const start = Date.now();
    const testCmd = isWindows ? ['cmd.exe', '/c', 'echo ok'] : ['sh', '-c', 'echo ok'];

    while (Date.now() - start < timeout) {
        try {
            await pveRequest('get', `/nodes/${NODE}/qemu/${vmid}/agent/ping`);
            const resp = await pveRequest('post', `/nodes/${NODE}/qemu/${vmid}/agent/exec`, { command: testCmd });
            if (resp?.data?.pid) {
                const pid = resp.data.pid;
                for (let i = 0; i < 10; i++) {
                    const status = await pveRequest('get', `/nodes/${NODE}/qemu/${vmid}/agent/exec-status?pid=${pid}`);
                    if (status.data.exited === 1) return true;
                    await new Promise(r => setTimeout(r, 500));
                }
            }
        } catch (err) {
            console.warn(`Guest Agent not ready yet: ${err.message}, retrying...`);
        }
        await new Promise(r => setTimeout(r, 2000));
    }
    throw new Error('Guest Agent did not become ready in time');
}

/** 写入脚本到虚拟机 */
async function writeFileToVM(vmid, remotePath, content) {
    const NODE = await getNode();
    const res = await pveRequest('post', `/nodes/${NODE}/qemu/${vmid}/agent/file-write`, {
        file: remotePath,
        content: Buffer.from(content, 'utf8').toString('base64'),
        encode: '0',
    });
    ensurePveOk(res, 'file-write 失败');
}

/** 执行脚本并等待执行结束，非 0 退出码视为失败 */
async function execScriptAndWait(vmid, execCmd, timeout = 600000) {
    const NODE = await getNode();

    const execRes = await pveRequest('post', `/nodes/${NODE}/qemu/${vmid}/agent/exec`, { command: execCmd });
    ensurePveOk(execRes, 'exec 失败');

    const pid = execRes?.data?.pid;
    if (!pid) {
        throw new Error('执行脚本未返回 pid');
    }

    const start = Date.now();
    while (Date.now() - start < timeout) {
        const statusRes = await pveRequest('get', `/nodes/${NODE}/qemu/${vmid}/agent/exec-status?pid=${pid}`);
        ensurePveOk(statusRes, '获取脚本执行状态失败');

        const status = statusRes?.data;
        if (status?.exited === 1) {
            if (status.exitcode !== 0) {
                const output = (status['err-data'] || status['out-data'] || '').trim();
                throw new Error(`第二磁盘初始化失败(exitcode=${status.exitcode}): ${output}`);
            }
            return status;
        }

        await new Promise(r => setTimeout(r, 1000));
    }

    throw new Error('第二磁盘初始化脚本执行超时');
}

/** 删除虚拟机内的临时脚本，失败只记录日志 */
async function removeScript(vmid, remotePath) {
    try {
        const delCmd = remotePath.startsWith('C:')
            ? ['cmd.exe', '/c', `del /f /q ${remotePath}`]
            : ['rm', '-f', remotePath];
        await pveRequest('post', `/nodes/${await getNode()}/qemu/${vmid}/agent/exec`, { command: delCmd });
    } catch (err) {
        console.warn('删除临时脚本失败:', err.message);
    }
}

/**
 * 初始化虚拟机内的第二块磁盘（供批量克隆使用）
 * @param {number} vmid - 虚拟机ID
 * @returns {Promise<boolean>} - 是否成功
 */
export const initSecondDisk = async (vmid) => {
    if (!vmid || isNaN(vmid)) {
        throw new Error('无效的 vmid 参数');
    }

    const NODE = await getNode();

    try {
        // 1️⃣ 启动 VM
        const statusRes = await pveRequest('get', `/nodes/${NODE}/qemu/${vmid}/status/current`);
        if (statusRes?.data?.qmpstatus !== 'running') {
            await pveRequest('post', `/nodes/${NODE}/qemu/${vmid}/status/start`);
            console.log(`[initVMSecondDisk] VM ${vmid} starting...`);
            await waitForVmRunning(vmid);
        }
        console.log(`[initVMSecondDisk] VM ${vmid} is running.`);

        // 2️⃣ 获取 VM 操作系统类型
        const vmOsType = await vmType(vmid);
        const isWindows = vmOsType === 'windows' || vmOsType === 'win7';

        // 3️⃣ 等待 Guest Agent 就绪
        console.log(`[initVMSecondDisk] Waiting for Guest Agent...`);
        await waitForAgentReady(vmid, isWindows);
        console.log(`[initVMSecondDisk] Guest Agent ready.`);

        // 4️⃣ 选择模板
        let scriptName, remotePath, execCmd;

        if (isWindows) {
            // win7 / win10 / win11 共用 disk.bat
            scriptName = 'disk.bat';
            remotePath = 'C:\\Windows\\Temp\\init-disk.bat';
            execCmd = ['cmd.exe', '/c', remotePath];
        } else if (vmOsType === 'linux') {
            scriptName = 'disk.sh';
            remotePath = '/tmp/init-disk.sh';
            // disk.sh 使用 bash 语法（[[ ]]、mapfile 等），需用 bash 执行
            execCmd = ['bash', remotePath];
        } else {
            throw new Error(`不支持的虚拟机系统类型: ${vmOsType}`);
        }

        const scriptPath = path.join(templatesDir, scriptName);
        if (!fs.existsSync(scriptPath)) {
            throw new Error(`磁盘初始化模板不存在: ${scriptPath}`);
        }

        // 读取模板（当前脚本无变量占位符，保留替换入口便于后续扩展）
        let content = fs.readFileSync(scriptPath, 'utf8');
        // Linux 脚本必须是 LF，避免在 Windows 上编辑后带入 CRLF 导致 bash 报 $'\r'
        if (!isWindows) content = content.replace(/\r\n/g, '\n');

        console.log(`[initVMSecondDisk] Template content prepared: ${scriptName}`);

        // 5️⃣ 写入脚本并执行初始化
        try {
            await writeFileToVM(vmid, remotePath, content);
            await execScriptAndWait(vmid, execCmd);
        } finally {
            await removeScript(vmid, remotePath);
        }

        console.log(`[initVMSecondDisk] Second disk initialized on VM ${vmid}.`);
        return true;

    } catch (err) {
        console.error(`[initVMSecondDisk] Failed to init second disk for VM ${vmid}:`, err);
        throw err;
    }
};
