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
async function execScriptAndWait(vmid, execCmd, timeout = 120000) {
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
                throw new Error(`修改主机名失败(exitcode=${status.exitcode}): ${output}`);
            }
            return status;
        }

        await new Promise(r => setTimeout(r, 500));
    }

    throw new Error('修改主机名脚本执行超时');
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
 * 修改虚拟机计算机名（供批量克隆使用）
 * @param {number} vmid - 虚拟机ID
 * @param {string} vmName - 新的计算机名
 * @returns {Promise<boolean>} - 是否成功
 */
export const updateVMName = async (vmid, vmName) => {
    if (!vmid || isNaN(vmid)) {
        throw new Error('无效的 vmid 参数');
    }
    if (!vmName || !String(vmName).trim()) {
        throw new Error('计算机名不能为空');
    }

    const newName = String(vmName).trim();
    const NODE = await getNode();

    try {
        // 1️⃣ 启动 VM
        const statusRes = await pveRequest('get', `/nodes/${NODE}/qemu/${vmid}/status/current`);
        if (statusRes?.data?.qmpstatus !== 'running') {
            await pveRequest('post', `/nodes/${NODE}/qemu/${vmid}/status/start`);
            console.log(`[setVMName] VM ${vmid} starting...`);
            await waitForVmRunning(vmid);
        }
        console.log(`[setVMName] VM ${vmid} is running.`);

        // 2️⃣ 获取 VM 操作系统类型
        const vmOsType = await vmType(vmid);
        const isWindows = vmOsType === 'windows' || vmOsType === 'win7';

        // 3️⃣ 等待 Guest Agent 就绪
        console.log(`[setVMName] Waiting for Guest Agent...`);
        await waitForAgentReady(vmid, isWindows);
        console.log(`[setVMName] Guest Agent ready.`);

        // 4️⃣ 选择模板
        let scriptName, remotePath, execCmd;

        if (vmOsType === 'win7') {
            scriptName = 'win7-name.bat';
            remotePath = 'C:\\Windows\\Temp\\set-name.bat';
            execCmd = ['cmd.exe', '/c', remotePath];
        } else if (vmOsType === 'windows') {
            scriptName = 'windows-name.bat';
            remotePath = 'C:\\Windows\\Temp\\set-name.bat';
            execCmd = ['cmd.exe', '/c', remotePath];
        } else if (vmOsType === 'linux') {
            scriptName = 'name.sh';
            remotePath = '/tmp/set-name.sh';
            // name.sh 使用了 bash 语法（[[ ]]、=~），需用 bash 执行
            execCmd = ['bash', remotePath];
        } else {
            throw new Error(`不支持的虚拟机系统类型: ${vmOsType}`);
        }

        const scriptPath = path.join(templatesDir, scriptName);
        if (!fs.existsSync(scriptPath)) {
            throw new Error(`主机名模板不存在: ${scriptPath}`);
        }

        // 读取模板并替换变量
        let content = fs.readFileSync(scriptPath, 'utf8')
            .replace(/#\{computername\}/g, newName);
        // Linux 脚本必须是 LF，避免在 Windows 上编辑后带入 CRLF 导致 bash 报 $'\r'
        if (!isWindows) content = content.replace(/\r\n/g, '\n');

        console.log(`[setVMName] Template content prepared: ${scriptName}`);

        // 5️⃣ 写入脚本并应用修改
        try {
            await writeFileToVM(vmid, remotePath, content);
            await execScriptAndWait(vmid, execCmd);
        } finally {
            await removeScript(vmid, remotePath);
        }

        console.log(`[setVMName] Computer name changed to ${newName} on VM ${vmid}.`);
        console.log(`[setVMName] Windows 需要重启后生效；批量克隆流程会在后续关机/开机步骤中自动完成。`);
        return true;

    } catch (err) {
        console.error(`[setVMName] Failed to set computer name for VM ${vmid}:`, err);
        throw err;
    }
};
