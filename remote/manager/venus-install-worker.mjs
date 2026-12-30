import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { promisify } from 'node:util';
import { setTimeout as delay } from 'node:timers/promises';
import { DatabaseSync } from 'node:sqlite';
import { openInstalls } from './venus-install.mjs';

const exec = promisify(execFile);
const [directory, project] = process.argv.slice(2, 4).map(path => resolve(path));
if (!directory || !project) throw Error('Expected private install directory and Venus checkout.');
const installer = join(project, 'scripts', 'install_venus.command');
// A separate SQLite lock stays held until this process exits, even after a crash.
// The account gateway continues to use the queue independently.
const lock = new DatabaseSync(join(directory, 'worker.lock'), { timeout: 0 });
while (!lock.isTransaction) {
    try { lock.exec('BEGIN IMMEDIATE'); }
    catch (error) {
        if (error.errcode !== 5) throw error;
        await delay(5000);
    }
}
const store = openInstalls(directory);
const devicectl = args => exec('/usr/bin/xcrun', ['devicectl', ...args, '--quiet', '--timeout', '20'], { timeout: 25000 });

async function connectedPhones() {
    const result = await devicectl(['list', 'devices', '--json-output', '-']);
    const devices = JSON.parse(result.stdout).result.devices;
    return devices.filter(device => {
        const { hardwareProperties: hardware, connectionProperties: connection } = device;
        return hardware.deviceType === 'iPhone' && hardware.reality === 'physical' &&
            connection.pairingState === 'paired' && connection.tunnelState === 'connected';
    }).map(device => device.hardwareProperties.udid);
}

async function authorizedPhone(job, work) {
    if (!/^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/.test(job.proof)) {
        throw Error('Invalid approval identifier');
    }
    for (const udid of await connectedPhones()) {
        const target = join(work, 'approval.json');
        try {
            // Read only the explicit approval file, never a device directory or user content.
            await devicectl(['device', 'copy', 'from', '--device', udid,
                '--domain-type', 'appDataContainer', '--domain-identifier', 'com.venus.VenusTools',
                '--source', 'Library/Application Support/VenusInstall/' + job.proof + '.json', '--destination', target]);
            const approval = JSON.parse(readFileSync(target, 'utf8'));
            if (approval.proof === job.proof && approval.owner === job.owner &&
                approval.package === job.package && approval.current === job.currentVersion) return udid;
        } catch {
            // Another phone can be connected or the target can still be locked.
        } finally { rmSync(target, { force: true }); }
    }
}

async function run(job) {
    const work = mkdtempSync(join(directory, 'work-'));
    const options = { cwd: project, maxBuffer: 16 * 1024 * 1024, timeout: 20 * 60 * 1000 };
    try {
        if (!job.package) {
            const file = join(work, 'Venus.ipa');
            const args = ['--personal-team', '--publish-to', file];
            const phones = await connectedPhones().catch(() => []);
            if (phones.length === 1) args.push('--device-id', phones[0]);
            const { stdout } = await exec(installer, args, options);
            const version = stdout.match(/^VENUS_VERSION=(\d{8}\.\d{4}\.r)$/m)?.[1];
            store.publish(file, version);
            store.finish(job.id, 'published', version);
            return;
        }
        const device = await authorizedPhone(job, work);
        if (!device) {
            store.finish(job.id, 'queued', '等待已确认的 iPhone 连接。请检查 Tailscale、配对和锁屏状态。');
            return;
        }
        const file = store.pin(job.id);
        if (createHash('sha256').update(readFileSync(file)).digest('hex') !== job.package) {
            throw Error('Package checksum mismatch');
        }
        const args = ['--personal-team', '--device-id', device, '--ipa', file, '--version', job.version];
        if (job.currentVersion === job.version) args.push('--renew');
        const { stdout } = await exec(installer, args, options);
        store.finish(job.id, 'installed', stdout.includes('请打开 Venus') ? '已安装，请打开 Venus 更新激活提醒。' : '已安装');
    } catch {
        // Do not expose Xcode logs, paths, credentials or device identifiers to accounts.
        store.finish(job.id, 'failed', job.package ? '安装未完成，请检查设备连接和 Xcode 签名后重试。' : '构建未完成，请检查 Xcode 签名和项目配置。');
    } finally { rmSync(work, { recursive: true, force: true }); }
}

store.recover();
let status = '安装主机已连接';
store.heartbeat(status);
setInterval(() => store.heartbeat(status), 10000);
while (true) {
    const job = store.claim();
    if (job) {
        status = job.package ? '正在处理安装' : '正在编译当前代码';
        store.heartbeat(status);
        await run(job);
        status = '安装主机已连接';
        store.heartbeat(status);
    }
    await delay(5000);
}
