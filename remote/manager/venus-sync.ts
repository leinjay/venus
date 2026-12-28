import { createHash } from 'node:crypto';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { DatabaseSync } from 'node:sqlite';

const blockSize = 512 * 1024;
const hash = /^[a-f0-9]{64}$/;
const uuid = '[A-F0-9]{8}-(?:[A-F0-9]{4}-){3}[A-F0-9]{12}';
const record = new RegExp('^(?:(?:task|chat|audio|analysis|meeting)/' + uuid +
    '|document/' + uuid + '/' + uuid + '|daily/[0-9]{4}-[0-9]{2}-[0-9]{2})$');

const preferences = new Set([
    'venus.appearance.skin', 'tasks.grid', 'tasks.calendarTimeline', 'tasks.sort', 'tasks.sortExplicit',
    'recordings.highQuality', 'atlas.navigation.city', 'atlas.navigation.3d', 'atlas.navigation.weatherSkin',
    'atlas.navigation.festivals',
].map(key => 'preference/' + key));

class InvalidRequest extends Error {}
function check(value: unknown): asserts value {
    if (!value) throw new InvalidRequest();
}

function validateHashes(value: unknown): asserts value is string[] {
    check(Array.isArray(value) && value.length <= 16384 &&
        value.every(item => typeof item === 'string' && hash.test(item)));
}

// Every operation, including block lookup, is scoped to the gateway's verified identity.
export function createVenusSync(path: string) {
    const db = new DatabaseSync(path, { timeout: 3000 });
    db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;' +
        'CREATE TABLE IF NOT EXISTS records (owner TEXT, id TEXT, version INTEGER NOT NULL, parts TEXT NOT NULL, PRIMARY KEY(owner,id));' +
        'CREATE TABLE IF NOT EXISTS blocks (owner TEXT, digest TEXT, bytes BLOB NOT NULL, touched INTEGER, PRIMARY KEY(owner,digest));' +
        'CREATE TABLE IF NOT EXISTS refs (owner TEXT, id TEXT, digest TEXT, PRIMARY KEY(owner,id,digest));' +
        'CREATE INDEX IF NOT EXISTS by_digest ON refs(owner,digest);' +
        'CREATE INDEX IF NOT EXISTS by_age ON blocks(touched);');
    const list = db.prepare('SELECT id,version FROM records WHERE owner=?');
    const get = db.prepare('SELECT version,parts FROM records WHERE owner=? AND id=?');
    const save = db.prepare('INSERT OR REPLACE INTO records VALUES(?,?,?,?)');
    const lookup = db.prepare('SELECT 1 FROM blocks WHERE owner=? AND digest=?');
    const download = db.prepare('SELECT bytes FROM blocks WHERE owner=? AND digest=?');
    const put = db.prepare('INSERT OR IGNORE INTO blocks VALUES(?,?,?,?)');
    const clear = db.prepare('DELETE FROM refs WHERE owner=? AND id=?');
    const link = db.prepare('INSERT INTO refs VALUES(?,?,?)');
    const collect = db.prepare('DELETE FROM blocks WHERE rowid IN (SELECT b.rowid FROM blocks b WHERE b.touched < ? ' +
        'AND NOT EXISTS (SELECT 1 FROM refs r WHERE r.owner=b.owner AND r.digest=b.digest) LIMIT 32)');
    let nextCollection = 0;

    function execute(owner: string, data: Record<string, unknown>) {
        check(data && typeof data === 'object');
        const { op, id, digest, bytes, parts, base } = data;
        if (op === 'index') {
            if (Date.now() > nextCollection) {
                collect.run(Date.now() - 7 * 86400000);
                nextCollection = Date.now() + 60000;
            }
            // Older clients only understand the original task and audio record types.
            const enabled = data.preferences === true;
            const versions = Object.fromEntries(list.all(owner)
                .filter(row => enabled || !preferences.has(String(row.id)))
                .map(row => [row.id, row.version]));
            return enabled ? { versions, preferences: true } : { versions };
        }
        if (op === 'missing') {
            const hashes = data.hashes;
            validateHashes(hashes);
            return { hashes: hashes.filter(item => !lookup.get(owner, item)) };
        }
        if (op === 'upload' || op === 'download') {
            check(typeof digest === 'string' && hash.test(digest));
            if (op === 'download') {
                const row = download.get(owner, digest);
                check(row);
                return { bytes: Buffer.from(row.bytes as Uint8Array).toString('base64') };
            }
            check(typeof bytes === 'string');
            const block = Buffer.from(bytes, 'base64');
            check(block.length > 0 && block.length <= blockSize &&
                createHash('sha256').update(block).digest('hex') === digest);
            put.run(owner, digest, block, Date.now());
            return {};
        }
        check(typeof id === 'string' && (record.test(id) || preferences.has(id)));
        if (op === 'get') {
            const row = get.get(owner, id);
            check(row);
            return { version: row.version, parts: JSON.parse(String(row.parts)) };
        }
        // [] is a permanent deletion marker. The first part is JSON, the rest are immutable attachments.
        check(op === 'put' && typeof base === 'number' && Number.isSafeInteger(base) && base >= 0);
        check(Array.isArray(parts) && parts.length <= 1024);
        if (preferences.has(id)) check(parts.length <= 1);
        for (const part of parts) {
            validateHashes(part);
            check(part.length > 0);
        }
        check(!parts.length || parts[0].length <= 128);
        const encoded = JSON.stringify(parts);
        db.exec('BEGIN IMMEDIATE');
        try {
            const row = get.get(owner, id);
            const version = Number(row?.version ?? 0);
            if (row?.parts === encoded) return { version }; // retry after a lost reply
            if (base !== version) return { conflict: true, version };
            clear.run(owner, id);
            for (const value of new Set<string>(parts.flat())) {
                check(lookup.get(owner, value));
                link.run(owner, id, value);
            }
            save.run(owner, id, version + 1, encoded);
            db.exec('COMMIT');
            return { version: version + 1 };
        } finally {
            if (db.isTransaction) db.exec('ROLLBACK');
        }
    }

    async function handle(req: IncomingMessage, res: ServerResponse, owner: string, valid: () => boolean) {
        const reply = (status: number, obj: unknown) => {
            res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'private, no-store' });
            res.end(JSON.stringify(obj));
        };
        if (req.method !== 'POST' || req.headers['content-type'] !== 'application/json') return reply(415, {});
        const chunks: Buffer[] = [];
        let size = 0;
        for await (const chunk of req) {
            size += chunk.length;
            if (size > 2 * 1024 * 1024) return reply(413, {});
            chunks.push(chunk);
        }
        if (!valid()) return reply(401, {});
        try {
            const input = JSON.parse(Buffer.concat(chunks).toString('utf8'));
            if (input?.accountId !== owner) return reply(403, {});
            reply(200, execute(owner, input));
        } catch (error) {
            if (error instanceof InvalidRequest || error instanceof SyntaxError) return reply(400, {});
            throw error;
        }
    }
    return { handle, close: () => db.close() };
}
