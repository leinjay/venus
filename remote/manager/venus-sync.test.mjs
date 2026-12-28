import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { Readable } from 'node:stream';
import { test } from 'node:test';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { mkdtempSync, rmSync } from 'node:fs';
import { createVenusSync } from './venus-sync.ts';

test('interrupted transfers, isolation, atomic publish, retries, edits, deletion and restart', async t => {
    const dir = mkdtempSync(join(tmpdir(), 'venus-sync-test-'));
    const open = () => createVenusSync(join(dir, 'test.sqlite'));
    let store = open();
    t.after(() => { store.close(); rmSync(dir, { recursive: true }); });
    const id = 'audio/00000000-0000-0000-0000-000000000001';
    const block = input => ({
        op: 'upload', bytes: input.toString('base64'), digest: createHash('sha256').update(input).digest('hex'),
    });
    async function call(data, status = 200, who = 'U000001', valid = true) {
        const req = Readable.from([Buffer.from(JSON.stringify({ accountId: who, ...data }))]);
        req.method = 'POST';
        req.headers = { 'content-type': 'application/json' };
        let result;
        await store.handle(req, {
            writeHead(code) { assert.equal(code, status); },
            end(text) { result = JSON.parse(text); },
        }, who, () => valid);
        return result;
    }
    const meta = block(Buffer.from('{"title":"会议"}'));
    const audio = block(Buffer.alloc(524288, 123));
    const index = { op: 'index' };
    const get = { op: 'get', id };
    const put = { op: 'put', id, base: 0, parts: [[meta.digest], [audio.digest, audio.digest]] };
    await call({ ...index, accountId: 'U000002' }, 403);
    await call(index, 401, 'U000001', false);
    await call({ ...audio, bytes: meta.bytes }, 400);
    await call(meta);
    await call(put, 400);
    assert.deepEqual(await call(index), { versions: {} });
    store.close();
    store = open();
    assert.deepEqual(await call({ op: 'missing', hashes: [meta.digest, audio.digest] }), { hashes: [audio.digest] });
    await call(audio);
    await call(audio);
    await call({ ...put, id: 'audio/../bad' }, 400);
    assert.deepEqual(await call(put), { version: 1 });
    assert.deepEqual(await call(put), { version: 1 });
    assert.deepEqual(await call(index, 200, 'U000002'), { versions: {} });
    await call(get, 400, 'U000002');
    await call(put, 400, 'U000002');
    const download = { op: 'download', digest: audio.digest };
    await call(download, 400, 'U000002');
    assert.equal((await call(download)).bytes, audio.bytes);
    assert.deepEqual(await call({ ...put, base: 1, parts: [['0'.repeat(64)]] }, 400), {}, 'invalid block');
    assert.deepEqual(await call(get), { version: 1, parts: put.parts });
    assert.deepEqual(await call({ ...put, base: 1, parts: [[meta.digest]] }), { version: 2 });
    assert.deepEqual(await call({ ...put, base: 1 }), { version: 2, conflict: true });
    assert.deepEqual(await call({ ...put, base: 2, parts: [] }), { version: 3 });
    store.close();
    store = open();
    assert.deepEqual(await call(get), { version: 3, parts: [] });
    assert.deepEqual(await call(index), { versions: { [id]: 3 } });
    assert.deepEqual(await call(put), { version: 3, conflict: true });

    const pref = 'preference/venus.appearance.skin';
    const options = { ...index, preferences: true };
    assert.deepEqual(await call(options), { versions: { [id]: 3 }, preferences: true });
    await call({ ...put, id: 'preference/private', parts: [[meta.digest]] }, 400);
    await call({ ...put, id: pref }, 400);
    const skin = block(Buffer.from('"sky"'));
    await call(skin);
    assert.deepEqual(await call({ ...put, id: pref, parts: [[skin.digest]] }), { version: 1 });
    assert.deepEqual(await call(index), { versions: { [id]: 3 } });
    assert.deepEqual(await call(options), { versions: { [id]: 3, [pref]: 1 }, preferences: true });
    assert.deepEqual(await call(options, 200, 'U000002'), { versions: {}, preferences: true });
    assert.deepEqual(await call({ ...get, id: pref }), { version: 1, parts: [[skin.digest]] });
});
