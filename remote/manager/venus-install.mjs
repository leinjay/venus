import { createHash, randomUUID } from 'node:crypto';
import { mkdirSync, linkSync, statSync, rmSync, readFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const versionFormat = /^\d{8}\.\d{4}\.r$/;
const packageFormat = /^[0-9a-f]{64}$/;
const proofFormat = /^[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}$/;
const active = "('pending','queued','installing','failed')";

export class InstallError extends Error {
    constructor(message, status = 400) {
        super(message);
        this.status = status;
    }
}

function requireValue(condition, message, status) {
    if (!condition) throw new InstallError(message, status);
}

export function openInstalls(directory) {
    const catalog = join(directory, 'packages');
    const pins = join(directory, 'requests');
    for (const folder of [directory, catalog, pins]) mkdirSync(folder, { recursive: true, mode: 0o700 });
    const db = new DatabaseSync(join(directory, 'install.sqlite'), { timeout: 5000 });
    db.exec(`
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=FULL;
        CREATE TABLE IF NOT EXISTS packages (
            id TEXT PRIMARY KEY, version TEXT NOT NULL, bytes INTEGER NOT NULL, created INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS requests (
            id TEXT PRIMARY KEY, owner TEXT NOT NULL, issuer TEXT NOT NULL, package TEXT NOT NULL,
            version TEXT NOT NULL, status TEXT NOT NULL, created INTEGER NOT NULL, updated INTEGER NOT NULL,
            proof TEXT, currentVersion TEXT, message TEXT NOT NULL DEFAULT ''
        );
        CREATE TABLE IF NOT EXISTS worker (
            id INTEGER PRIMARY KEY CHECK(id=1), heartbeat INTEGER NOT NULL, status TEXT NOT NULL
        );
    `);
    const all = sql => db.prepare(sql);
    const packages = all('SELECT * FROM packages ORDER BY created DESC, rowid DESC');
    const findPackage = all('SELECT * FROM packages WHERE id=?');
    const request = all('SELECT * FROM requests WHERE id=?');
    const setStatus = all('UPDATE requests SET status=?,updated=?,message=? WHERE id=?');
    const pin = id => join(pins, id + '.ipa');
    const ipa = id => join(catalog, id + '.ipa');
    function transaction(work) {
        db.exec('BEGIN IMMEDIATE');
        try {
            const value = work();
            db.exec('COMMIT');
            return value;
        } finally {
            if (db.isTransaction) db.exec('ROLLBACK');
        }
    }

    function list(actor) {
        const rows = all(`SELECT id,owner,issuer,package,version,status,created,updated,message FROM requests
            WHERE owner=? OR issuer=? ORDER BY created DESC, rowid DESC`).all(actor.accountId, actor.accountId);
        const worker = all('SELECT * FROM worker WHERE id=1').get();
        return { packages: packages.all(), requests: rows, admin: actor.canCreate,
            online: !!worker && Date.now() - worker.heartbeat < 45000, worker: worker?.status ?? '未连接安装主机' };
    }

    function command(actor, fields, enabled) {
        const owner = actor.accountId;
        const action = fields.get('action');
        let released;
        const result = transaction(() => {
            const now = Date.now();
            const id = fields.get('id');
            const pkg = fields.get('package');
            const target = fields.get('target');
            const proof = fields.get('proof');
            const currentVersion = fields.get('current');
            if (action === 'build') {
                requireValue(actor.canCreate, '需要管理员权限。', 403);
                requireValue(!all("SELECT 1 FROM requests WHERE package='' AND status IN ('queued','installing')").get(),
                    '已有构建正在处理。', 409);
                all("INSERT INTO requests(id,owner,issuer,package,version,status,created,updated) VALUES(?,?,?,'','','queued',?,?)")
                    .run(randomUUID(), owner, owner, now, now);
                return;
            }
            if (action === 'cancel') {
                const job = request.get(id);
                requireValue(job && (job.owner === owner || job.issuer === owner), '没有权限操作这条请求。', 403);
                requireValue(['pending','queued','failed'].includes(job.status), '这条请求已开始或已结束。', 409);
                setStatus.run('cancelled', now, '', id);
                released = id;
                return;
            }
            requireValue(['request','self','approve','retry'].includes(action), '无效的安装操作。');
            requireValue(packageFormat.test(pkg), '安装包标识无效。');
            const sending = action === 'request';
            const newJob = sending || action === 'self';
            if (sending) {
                requireValue(actor.canCreate, '需要管理员权限。', 403);
                requireValue(enabled(target), '目标账号不可用。', 409);
            }
            const recipient = sending ? target : owner;
            const job = newJob ? findPackage.get(pkg) : request.get(id);
            requireValue(job, '安装包或请求已变更，请刷新。', 409);
            if (!newJob) {
                requireValue(job.owner === owner && job.package === pkg, '请求与账号或安装包不匹配。', 403);
                requireValue(job.status === (action === 'approve' ? 'pending' : 'failed'), '请求状态已变更。', 409);
            }
            if (!sending) {
                requireValue(proofFormat.test(proof) && (currentVersion === 'unknown' || versionFormat.test(currentVersion)),
                    '需要在目标 iPhone 上确认安装。');
                const older = job.version < (packages.get()?.version ?? job.version) ||
                    (currentVersion !== 'unknown' && job.version < currentVersion);
                requireValue(!older || fields.get('confirmOlder') === job.version, '指定包较旧，请再次确认版本。', 409);
                requireValue(!all("SELECT 1 FROM requests WHERE owner=? AND status IN ('queued','installing') AND package!=''").get(),
                    '已有安装正在处理。', 409);
            }
            if (newJob) {
                requireValue(!all(`SELECT 1 FROM requests WHERE owner=? AND package=? AND status IN ${active}`).get(recipient, pkg),
                    '已有相同安装请求，请查看请求列表。', 409);
                const jobID = randomUUID();
                // A pending request keeps its own immutable link even after the catalogue rotates.
                linkSync(ipa(pkg), pin(jobID));
                try {
                    all('INSERT INTO requests(id,owner,issuer,package,version,status,created,updated,proof,currentVersion) VALUES(?,?,?,?,?,?,?,?,?,?)')
                        .run(jobID, recipient, owner, pkg, job.version, sending ? 'pending' : 'queued', now, now,
                            sending ? null : proof, sending ? null : currentVersion);
                } catch (err) {
                    rmSync(pin(jobID), { force: true });
                    throw err;
                }
            } else {
                all("UPDATE requests SET status='queued',updated=?,proof=?,currentVersion=?,message='' WHERE id=?")
                    .run(now, proof, currentVersion, id);
            }
        });
        if (released) rmSync(pin(released), { force: true });
        return result ?? list(actor);
    }

    function publish(file, version) {
        requireValue(versionFormat.test(version), '构建版本格式无效。');
        const id = createHash('sha256').update(readFileSync(file)).digest('hex');
        const bytes = statSync(file).size;
        const removed = transaction(() => {
            if (!existsSync(ipa(id))) linkSync(file, ipa(id));
            all('INSERT OR IGNORE INTO packages VALUES(?,?,?,?)').run(id, version, bytes, Date.now());
            const old = packages.all().slice(3);
            for (const row of old) all('DELETE FROM packages WHERE id=?').run(row.id);
            return old;
        });
        for (const row of removed) rmSync(ipa(row.id), { force: true });
        return id;
    }

    function claim() {
        return transaction(() => {
            const job = all("SELECT * FROM requests WHERE status='queued' ORDER BY updated, rowid LIMIT 1").get();
            if (job) setStatus.run('installing', Date.now(), '', job.id);
            return job;
        });
    }
    function finish(id, status, message = '') {
        transaction(() => {
            requireValue(request.get(id)?.status === 'installing', '请求已变更。', 409);
            setStatus.run(status, Date.now(), message, id);
            if (status !== 'queued') all('UPDATE requests SET proof=NULL WHERE id=?').run(id);
        });
        if (status === 'installed' || status === 'published') rmSync(pin(id), { force: true });
    }
    function heartbeat(status) {
        all('INSERT OR REPLACE INTO worker VALUES(1,?,?)').run(Date.now(), status);
    }
    function recover() {
        all("UPDATE requests SET status='failed',proof=NULL,message='安装主机中断，请核对设备后重试。' WHERE status='installing'").run();
    }
    return { list, command, publish, claim, finish, heartbeat, recover, pin, close: () => db.close() };
}
