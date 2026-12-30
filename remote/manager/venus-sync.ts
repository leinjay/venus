import { createHash } from 'node:crypto';
import { readFileSync, readSync } from 'node:fs';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { DatabaseSync } from 'node:sqlite';
import { join } from 'node:path';

const hash = /^[a-f0-9]{64}$/;
const uuid = '[A-F0-9]{8}-(?:[A-F0-9]{4}-){3}[A-F0-9]{12}';
const recordIds: Record<string, string> = {
    preference: 'preference/{key}',
    task: 'task/{uuid}', chat: 'chat/{uuid}', daily: 'daily/{yyyy-mm-dd}',
    audio: 'audio/{uuid}', analysis: 'analysis/{uuid}', meeting: 'meeting/{uuid}',
    document: 'document/{uuid}/{uuid}',
};
export function loadSyncPolicy(path: string) {
    const source = JSON.parse(readFileSync(path, 'utf8'));
    const archive = !!source && Object.hasOwn(source,'conversationSync');
    const policy = archive ? source.conversationSync : source;
    const types = archive ? {chat:source.scenes?.task?.archive,daily:source.scenes?.daily?.archive} : policy?.recordTypes;
    const deletion = policy?.deletion;
    const expected = archive ? ['chat', 'daily'] : ['preference', 'task', 'audio', 'analysis', 'meeting', 'document'];
    const allowedKeys = types?.preference?.allowedKeys ?? [];
    if (policy?.version !== 1 || policy.endpoint !== (archive ? '/oauth2/venus-gpt/conversation-sync' : '/oauth2/venus-sync/v1') ||
        (archive && policy.recordTypes !== undefined) ||
        policy.transfer?.metadata !== 'json' || policy.transfer?.attachments !== 'sha256-base64-blocks' ||
        policy.transfer?.blockBytes !== 512 * 1024 || policy.transfer?.conflict !== 'server-version-wins' ||
        policy.transfer?.businessSchemaOwner !== 'venus-client' ||
        !types || typeof types !== 'object' || Array.isArray(types) ||
        !Array.isArray(allowedKeys) || (!archive && !allowedKeys.length) ||
        allowedKeys.some((key: unknown) => typeof key !== 'string' || !/^[A-Za-z0-9._-]{1,80}$/.test(key)) ||
        new Set(allowedKeys).size !== allowedKeys.length ||
        Object.keys(types).length !== expected.length ||
        expected.some(kind => !Object.hasOwn(types, kind)) ||
        Object.entries(types).some(([kind, entry]) => {
            const item = entry as {id?: string; content?: unknown};
            return recordIds[kind] !== item?.id ||
                !Array.isArray(item?.content) || !item.content.length ||
                item.content.some((part: unknown) => {
                    const value = part as Record<string, unknown>;
                    return !value || typeof value !== 'object' ||
                        ['name','path','form','detail'].some(field => typeof value[field] !== 'string' || !value[field]);
                });
        }) ||
        !deletion || !Array.isArray(deletion.permanentMarker) || deletion.permanentMarker.length ||
        deletion.deletedRecordRetentionDays !== null ||
        !Array.isArray(deletion.immediateContentDeletionFor) ||
        (archive ? deletion.immediateContentDeletionFor.length !== 2 ||
            !['chat', 'daily'].every(kind => deletion.immediateContentDeletionFor.includes(kind)) :
            deletion.immediateContentDeletionFor.length !== 0) ||
        !Number.isSafeInteger(deletion.unreferencedBlockRetentionDays) ||
        deletion.unreferencedBlockRetentionDays < 1 || deletion.unreferencedBlockRetentionDays > 3650 ||
        !Number.isSafeInteger(deletion.collectionBatchSize) ||
        deletion.collectionBatchSize < 1 || deletion.collectionBatchSize > 1024) {
        throw new Error('Invalid Venus sync policy: ' + path);
    }
    const ids = Object.keys(types).filter(kind => kind !== 'preference').map(kind => recordIds[kind].replaceAll('{uuid}', uuid)
        .replace('{yyyy-mm-dd}', '[0-9]{4}-[0-9]{2}-[0-9]{2}')
        .replace('{key}', '[A-Za-z0-9._-]{1,80}'));
    return { blockSize: policy.transfer.blockBytes as number,
        record: new RegExp('^(?:' + ids.join('|') + ')$'),
        preferences: new Set<string>(allowedKeys.map((key: string) => 'preference/' + key)),
        immediateContentDeletionFor: new Set<string>(deletion.immediateContentDeletionFor),
        blockRetentionMs: deletion.unreferencedBlockRetentionDays * 86400000 as number,
        collectionBatchSize: deletion.collectionBatchSize as number };
}

class InvalidRequest extends Error {}
function check(value: unknown): asserts value {
    if (!value) throw new InvalidRequest();
}

function validateHashes(value: unknown): asserts value is string[] {
    check(Array.isArray(value) && value.length <= 16384 &&
        value.every(item => typeof item === 'string' && hash.test(item)));
}

// Every operation, including block lookup, is scoped to the gateway's verified identity.
export function createVenusSync(path: string, memory?: {
    sourceChanged(owner:string, kind:'task'|'audio'|'chat'|'daily', id:string, deleted:boolean|null, chat?:string):void;
}, policyPath = join(process.cwd(), 'config/nginx-manager/venus-sync.json'), taskExists?: (owner:string,id:string)=>boolean) {
    const { blockSize, record, preferences, immediateContentDeletionFor, blockRetentionMs, collectionBatchSize } = loadSyncPolicy(policyPath);
    const db = new DatabaseSync(path, { timeout: 3000 });
    db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;' +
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
    const markRemoved = db.prepare('UPDATE blocks SET touched=? WHERE owner=? AND digest IN ' +
        '(SELECT digest FROM refs WHERE owner=? AND id=?)');
    const eraseRemoved = db.prepare('DELETE FROM blocks WHERE owner=? AND digest IN ' +
        '(SELECT digest FROM refs WHERE owner=? AND id=?) AND NOT EXISTS ' +
        '(SELECT 1 FROM refs r WHERE r.owner=blocks.owner AND r.digest=blocks.digest AND r.id<>?)');
    const clear = db.prepare('DELETE FROM refs WHERE owner=? AND id=?');
    const link = db.prepare('INSERT INTO refs VALUES(?,?,?)');
    const collect = db.prepare('DELETE FROM blocks WHERE rowid IN (SELECT b.rowid FROM blocks b WHERE b.touched < ? ' +
        'AND NOT EXISTS (SELECT 1 FROM refs r WHERE r.owner=b.owner AND r.digest=b.digest) LIMIT ' + collectionBatchSize + ')');
    let nextCollection = 0;

    // Keep pending events in the same commit as the sync manifest. The memory
    // database is separate, so replay them before accepting further sync writes.
    db.exec('CREATE TABLE IF NOT EXISTS memory_events (seq INTEGER PRIMARY KEY, owner TEXT NOT NULL, kind TEXT NOT NULL, source TEXT NOT NULL, deleted INTEGER, chat TEXT)');
    const enqueue = db.prepare('INSERT INTO memory_events(owner,kind,source,deleted,chat) VALUES(?,?,?,?,?)');
    const first = db.prepare('SELECT * FROM memory_events ORDER BY seq LIMIT 1');
    const ack = db.prepare('DELETE FROM memory_events WHERE seq=?');
    let pending = true;
    function flush() {
        if (!memory || !pending) return;
        for (let row; (row = first.get());) {
            memory.sourceChanged(String(row.owner),row.kind as 'task'|'audio'|'chat'|'daily',String(row.source),
                row.deleted===null ? null : !!row.deleted,row.chat ? String(row.chat) : undefined);
            ack.run(row.seq);
        }
        pending = false;
    }
    function readJson(owner: string, hashes: string[]) {
        const chunks = hashes.map(digest => {
            const block = download.get(owner, digest);
            check(block);
            return block.bytes as Uint8Array;
        });
        return Buffer.concat(chunks).toString('utf8');
    }
    function metadata(owner:string, encoded:string) {
        const [hashes] = JSON.parse(encoded);
        if (!hashes) return;
        try { return JSON.parse(readJson(owner, hashes)); } catch { return; }
    }
    const chatKey = new RegExp('^'+uuid+'$');
    function track(owner:string, key:string, encoded:string, before:string|undefined, reset:boolean) {
        if (!memory) return;
        const [type,id] = key.split('/');
        if (type!=='task' && type!=='audio' && type!=='chat' && type!=='daily') return;
        let deleted:number|null = encoded==='[]' ? 1 : 0;
        let chat:string|undefined;
        let validChat=type!=='chat' || !!deleted;
        if (type==='task' && !deleted) {
            const task = metadata(owner,encoded)?.task;
            if (task?.id!==id) return;
            deleted = Number(typeof task.deletedAt==='number');
        }
        if (type==='chat' || (type==='task' && (deleted || reset))) {
            // A chat can disappear before its task in an alphabetically sorted sync.
            const parts = type==='chat' ? (deleted ? before : encoded) : get.get(owner,'chat/'+id)?.parts;
            if (parts && parts!=='[]') {
                const value = metadata(owner,String(parts));
                if (value?.taskID===id && typeof value.id==='string' && chatKey.test(value.id)) {
                    validChat=value.id===id || !(taskExists?.(owner,value.id) ?? get.get(owner,'task/'+value.id));
                    if (validChat && value.id!==id) chat=value.id;
                }
            }
            if (!validChat) return;
        }
        // Delete and restore may be coalesced into one live task upload while offline.
        if (reset && deleted===0) enqueue.run(owner,type,id,1,chat??null);
        enqueue.run(owner,type,id,deleted,chat??null);
        pending = true;
    }
    flush();

    function execute(owner: string, data: Record<string, unknown>) {
        flush();
        check(data && typeof data === 'object');
        const { op, id, digest, bytes, parts, base } = data;
        if (op === 'index') {
            if (Date.now() > nextCollection) {
                collect.run(Date.now() - blockRetentionMs);
                nextCollection = Date.now() + 60000;
            }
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
        check(Array.isArray(parts));
        return publish(owner, id, base, parts, data.resetMemory === true);
    }

    function publish(owner: string, id: string, base: number, build: string[][] | (() => string[][]), reset = false) {
        db.exec('BEGIN IMMEDIATE');
        try {
            const row = get.get(owner, id);
            const version = Number(row?.version ?? 0);
            if (typeof build === 'function' && base !== version) return { conflict: true, version };
            const parts = typeof build === 'function' ? build() : build;
            check(parts.length <= 1024 && (!preferences.has(id) || parts.length <= 1));
            for (const part of parts) {
                validateHashes(part);
                check(part.length > 0);
            }
            check(!parts.length || parts[0].length <= 128);
            const encoded = JSON.stringify(parts);
            if (row?.parts === encoded) return { version }; // retry after a lost reply
            if (base !== version) return { conflict: true, version };
            for (const value of new Set<string>(parts.flat())) check(lookup.get(owner, value));
            track(owner,id,encoded,row?.parts as string|undefined,reset);
            // Retention starts when the old manifest stops referring to a block.
            const immediate = encoded === '[]' && immediateContentDeletionFor.has(id.split('/')[0]);
            if (immediate) eraseRemoved.run(owner, owner, id, id);
            else markRemoved.run(Date.now(), owner, owner, id);
            clear.run(owner, id);
            for (const value of new Set<string>(parts.flat())) {
                link.run(owner, id, value);
            }
            save.run(owner, id, version + 1, encoded);
            db.exec('COMMIT');
            flush();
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
    // MCP reads live manifests by kind. Only the first part is JSON.
    const byKind = db.prepare("SELECT id,version,parts FROM records WHERE owner=? AND id GLOB ? AND parts!='[]' ORDER BY id");
    const byId = db.prepare("SELECT id,version,parts FROM records WHERE owner=? AND id=? AND parts!='[]'");
    function* liveRecords(owner: string, prefix: string, suffix?: string) {
        const rows = suffix ? byId.iterate(owner, prefix + suffix) : byKind.iterate(owner, prefix + '*');
        for (const row of rows) {
            const key = String(row.id);
            if (!record.test(key)) continue;
            const [hashes, ...attachments] = JSON.parse(String(row.parts)) as string[][];
            yield { id: key.slice(prefix.length), version: Number(row.version),
                json: readJson(owner, hashes), attachments: attachments.length };
        }
    }
    function taskRecords(owner: string, taskId?: string) {
        return liveRecords(owner, 'task/', taskId);
    }
    function recordingRecords(owner: string, kind: 'audio' | 'analysis' | 'meeting' | 'document', id?: string) {
        return liveRecords(owner, kind + '/', id);
    }
    function recordingDocuments(owner: string, id: string) {
        return liveRecords(owner, 'document/' + id + '/');
    }
    const blockLength = db.prepare('SELECT length(bytes) AS size FROM blocks WHERE owner=? AND digest=?');
    function recordingAttachment(owner: string, key: string, part: number, offset: number, limit: number) {
        check(record.test(key) && /^(audio|document)\//.test(key));
        const row = byId.get(owner, key);
        if (!row) return;
        const hashes = (JSON.parse(String(row.parts)) as string[][])[part + 1];
        if (!hashes) return;
        const chunks: Buffer[] = [];
        let size = 0;
        for (const digest of hashes) {
            const length = Number(blockLength.get(owner, digest)?.size);
            check(length > 0);
            const end = size + length;
            if (end > offset && size < offset + limit) {
                const bytes = download.get(owner, digest)?.bytes as Uint8Array;
                chunks.push(Buffer.from(bytes.subarray(Math.max(0, offset - size), offset + limit - size)));
            }
            size = end;
        }
        return { size, bytes: Buffer.concat(chunks) };
    }
    function storeBlock(owner: string, block: Buffer) {
        const digest = createHash('sha256').update(block).digest('hex');
        put.run(owner, digest, block, Date.now());
        return digest;
    }
    function storeMetadata(owner: string, value: object) {
        const bytes = Buffer.from(JSON.stringify(value));
        check(bytes.length <= blockSize * 128);
        const hashes = [];
        for (let i = 0; i < bytes.length; i += blockSize) {
            hashes.push(storeBlock(owner, bytes.subarray(i, i + blockSize)));
        }
        return hashes;
    }
    function insertRecording(owner: string, uuid: string, value: object, fd: number, size: number) {
        const id = 'audio/' + uuid;
        check(record.test(id) && size > 0 && size <= 16384 * blockSize);
        flush();
        const result = publish(owner, id, 0, () => {
            const audio = [];
            for (let offset = 0; offset < size; offset += blockSize) {
                const block = Buffer.allocUnsafe(Math.min(blockSize, size - offset));
                check(readSync(fd, block, 0, block.length, offset) === block.length);
                audio.push(storeBlock(owner, block));
            }
            return [storeMetadata(owner, value), audio];
        });
        check(!result.conflict && result.version === 1);
    }
    function saveTask(owner: string, uuid: string, value: object, base: number) {
        const id = 'task/' + uuid;
        check(record.test(id));
        const previous = get.get(owner, id);
        if (Number(previous?.version ?? 0) !== base || previous?.parts === '[]') return;
        const attachments = previous ? JSON.parse(String(previous.parts)).slice(1) : [];
        flush();
        const result = publish(owner, id, base, () => [storeMetadata(owner, value), ...attachments]);
        if (!result.conflict) return result.version;
    }
    function insertTask(owner: string, uuid: string, value: object) {
        check(saveTask(owner, uuid, value, 0) === 1);
    }
    return { handle, taskRecords, insertTask, saveTask, recordingRecords, recordingDocuments, recordingAttachment, insertRecording,
        hasTask:(owner:string,id:string)=>!!get.get(owner,'task/'+id), close: () => db.close() };
}

// Upgrade existing installations before either sync index is served. Copy first,
// then remove the legacy manifest; rerunning after an interruption is safe.
export function migrateConversationRecords(syncPath:string, memoryPath:string, memory?:{
    sourceChanged(owner:string,kind:'chat'|'daily',id:string,deleted:boolean,chat?:string):void;
}) {
    const source=new DatabaseSync(syncPath,{timeout:3000});
    const target=new DatabaseSync(memoryPath,{timeout:3000});
    try {
        source.exec('PRAGMA secure_delete=ON');
        target.exec('PRAGMA secure_delete=ON');
        const rows=source.prepare("SELECT owner,id,version,parts FROM records WHERE id GLOB 'chat/*' OR id GLOB 'daily/*'");
        const sourceBlock=source.prepare('SELECT bytes,touched FROM blocks WHERE owner=? AND digest=?');
        const destination=target.prepare('SELECT version,parts FROM records WHERE owner=? AND id=?');
        const addRecord=target.prepare('INSERT INTO records(owner,id,version,parts) VALUES(?,?,?,?)');
        const addBlock=target.prepare('INSERT OR IGNORE INTO blocks(owner,digest,bytes,touched) VALUES(?,?,?,?)');
        const addRef=target.prepare('INSERT OR IGNORE INTO refs(owner,id,digest) VALUES(?,?,?)');
        const removeRef=source.prepare('DELETE FROM refs WHERE owner=? AND id=?');
        const removeRecord=source.prepare('DELETE FROM records WHERE owner=? AND id=?');
        const removeBlock=source.prepare('DELETE FROM blocks WHERE owner=? AND digest=? AND NOT EXISTS (SELECT 1 FROM refs WHERE owner=? AND digest=?)');
        for (const row of rows.all()) {
            const owner=String(row.owner),id=String(row.id);
            const [kind,sourceId]=id.split('/') as ['chat'|'daily',string];
            const existing=destination.get(owner,id);
            const parts=JSON.parse(String(row.parts)) as string[][];
            if (!existing) {
                const digests=[...new Set<string>(parts.flat())];
                target.exec('BEGIN IMMEDIATE');
                try {
                    for (const digest of digests) {
                        const block=sourceBlock.get(owner,digest);
                        if (!block) throw Error('Missing legacy conversation block');
                        addBlock.run(owner,digest,block.bytes,block.touched);
                        addRef.run(owner,id,digest);
                    }
                    addRecord.run(owner,id,row.version,row.parts);
                    target.exec('COMMIT');
                } catch(error) { target.exec('ROLLBACK'); throw error; }
            }
            if (!existing || (Number(existing.version)===Number(row.version) && String(existing.parts)===String(row.parts))) {
                let chat:string|undefined;
                let validSource=kind!=='chat' || parts.length===0;
                if (kind==='chat' && parts.length) {
                    const bytes=Buffer.concat(parts[0].map(digest=>sourceBlock.get(owner,digest)?.bytes as Uint8Array));
                    const value=JSON.parse(bytes.toString('utf8'));
                    if (value?.taskID===sourceId && typeof value.id==='string' &&
                        new RegExp('^'+uuid+'$').test(value.id)) {
                        validSource=value.id===sourceId ||
                            !source.prepare('SELECT 1 FROM records WHERE owner=? AND id=?').get(owner,'task/'+value.id);
                        if (validSource && value.id!==sourceId) chat=value.id;
                    }
                }
                if (validSource) memory?.sourceChanged(owner,kind,sourceId,parts.length===0,chat);
            }
            source.exec('BEGIN IMMEDIATE');
            try {
                const hashes=source.prepare('SELECT digest FROM refs WHERE owner=? AND id=?').all(owner,id);
                removeRef.run(owner,id);
                removeRecord.run(owner,id);
                for (const item of hashes) removeBlock.run(owner,item.digest,owner,item.digest);
                source.exec('COMMIT');
            } catch(error) { source.exec('ROLLBACK'); throw error; }
        }
    } finally { source.close(); target.close(); }
}
