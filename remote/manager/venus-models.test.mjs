import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createDecipheriv, createECDH, hkdfSync, randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { aliyunKeyEnvelope, atlasKeyEnvelope } from './venus-account-keys.ts';
import { modelKeyEnvelope } from './venus-model-keys.ts';
import { defaultMemory } from './memory-policy.ts';
import { relayGPT } from './venus-gpt.ts';

const owner = 'U000042', model = 'gpt-5.4-mini';

function decrypt(reply, device, csrf, scope) {
    const shared = device.computeSecret(Buffer.from(reply.body.publicKey, 'base64'));
    const info = Buffer.from(scope + '/' + owner);
    const key = hkdfSync('sha256', shared, Buffer.from(csrf), info, 32);
    const box = Buffer.from(reply.body.box, 'base64');
    const decoder = createDecipheriv('aes-256-gcm', Buffer.from(key), box.subarray(0, 12));
    decoder.setAuthTag(box.subarray(-16));
    decoder.setAAD(info);
    const clear = Buffer.concat([decoder.update(box.subarray(12, -16)), decoder.final()]);
    return JSON.parse(clear.toString());
}

test('Atlas sends only the current AMap key to its authenticated device, independently of model setup', t => {
    const dir = mkdtempSync(join(tmpdir(), 'venus-atlas-'));
    t.after(() => rmSync(dir, { recursive: true }));
    const config = join(dir, 'alimap.json');
    const csrf = randomUUID(), device = createECDH('prime256v1');
    const fields = new URLSearchParams({ device: device.generateKeys().toString('base64url'), csrf, accountId: owner });
    const run = () => atlasKeyEnvelope(dir, owner, csrf, fields);
    assert.equal(run().status, 503);
    for (const invalid of ['{', '{}', '{"apiKey":"invalid"}', '{"apiKey":123}']) {
        writeFileSync(config, invalid);
        assert.deepEqual(run(), { status: 503, body: {} });
    }
    for (let i = 0; i < 2; ++i) {
        const amap = randomUUID().replaceAll('-', '');
        writeFileSync(config, '\uFEFF{"apiKey":" ' + amap + ' ","extra":"private",\r\n}');
        const reply = run();
        assert.equal(reply.status, 200);
        assert(!JSON.stringify(reply).includes(amap));
        assert.deepEqual(decrypt(reply, device, csrf, 'venus-atlas-key-v1'), { amap });
        assert.throws(() => decrypt(reply, device, csrf, 'venus-model-keys-v1'));
    }
    assert.equal(atlasKeyEnvelope(dir, 'U000099', csrf, fields).status, 403);
    assert.equal(atlasKeyEnvelope(dir, owner, 'wrong', fields).status, 403);
    fields.set('device', 'invalid');
    assert.equal(run().status, 400);
    fields.append('accountId', owner);
    assert.equal(run().status, 403);
});

test('setup binds the device and account, sends only Aliyun and model IDs', t => {
    const dir = mkdtempSync(join(tmpdir(), 'venus-keys-'));
    t.after(() => rmSync(dir, { recursive: true }));
    const aliyun = randomUUID(), csrf = randomUUID();
    const device = createECDH('prime256v1');
    const fields = new URLSearchParams({ device: device.generateKeys().toString('base64url'), csrf, accountId: owner });
    const run = () => modelKeyEnvelope(dir, owner, csrf, fields, [model]);
    assert.equal(run().status, 503);
    writeFileSync(join(dir, 'alicloud.json'), '\uFEFF{"apiKey":"' + aliyun + '",\r\n}');
    const independent = aliyunKeyEnvelope(dir, owner, csrf, fields);
    assert.equal(independent.status, 503);
    assert.equal(atlasKeyEnvelope(dir, owner, csrf, fields).status, 503);
    const reply = run();
    assert.equal(reply.status, 200);
    assert(!JSON.stringify(reply).includes(aliyun));
    assert.deepEqual(decrypt(reply, device, csrf, 'venus-model-keys-v1'), { aliyun, models: [model] });
    assert.equal(modelKeyEnvelope(dir, 'U000099', csrf, fields, [model]).status, 403);
    assert.equal(modelKeyEnvelope(dir, owner, 'wrong', fields, [model]).status, 403);
    fields.set('device', 'invalid');
    assert.equal(run().status, 400);
});

test('the expanded model catalog includes allowed Tencent models and keeps the Tencent key on Manager', t => {
    const dir = mkdtempSync(join(tmpdir(), 'venus-catalog-'));
    t.after(() => rmSync(dir, { recursive: true }));
    const gpt = 'gpt-6.2-sol';
    const policy = {
        enabled: true,
        sources: {
            openai: { enabled: false, credentialFile: 'openai.json', models: [{ id: gpt, efforts: ['low'], search: false }] },
            codex: { enabled: true, executable: '/usr/bin/false', models: [gpt], efforts: ['low'] },
            aliyun: { enabled: true, credentialFile: 'alicloud.json', model: 'qwen-plus', chatModels: ['qwen-plus'], transcriptionModels: ['qwen-asr'] },
            tencent: { enabled: true, credentialFile: 'tencentcloud.json', chatModels: ['hy4', 'hy3'] }
        },
        purposes: {
            assistant: { enabled: false, source: 'openai' }, listen: { enabled: false, source: 'openai' },
            daguRecommendations: { enabled: false, source: 'openai' }, daguTranslation: { enabled: false, source: 'codex' },
            cloudVoice: { enabled: true, source: 'aliyun' },
            venusGPTChat: { enabled: true, source: 'codex', models: [gpt], defaultModel: gpt },
            venusDomesticChat: { enabled: true, source: 'aliyun', tencentModels: ['hy4'] },
            venusTranscription: { enabled: true, source: 'aliyun', models: ['qwen-asr'] }
        }
    };
    writeFileSync(join(dir, 'ai_model.json'), JSON.stringify(policy));
    writeFileSync(join(dir, 'ai_memory.json'), JSON.stringify(defaultMemory()));
    const aliyun = randomUUID(), tencent = randomUUID(), csrf = randomUUID();
    writeFileSync(join(dir, 'alicloud.json'), JSON.stringify({ apiKey: aliyun }));
    writeFileSync(join(dir, 'tencentcloud.json'), JSON.stringify({ apiKey: tencent }));
    const device = createECDH('prime256v1');
    const fields = new URLSearchParams({ device: device.generateKeys().toString('base64url'), csrf, accountId: owner, catalog: '2' });
    const reply = modelKeyEnvelope(dir, owner, csrf, fields, [gpt]);
    assert.equal(reply.status, 200);
    assert.deepEqual(decrypt(reply, device, csrf, 'venus-model-keys-v1'), {
        aliyun, models: [gpt], defaultModel: gpt, gptOptions: { [gpt]: { efforts: ['low'], fast: false } },
        domesticModels: ['qwen-plus', 'hy4'], tencentModels: ['hy4'], transcriptionModels: ['qwen-asr']
    });
    assert.equal(aliyunKeyEnvelope(dir, owner, csrf, fields).status, 403);
    fields.delete('catalog');
    assert.deepEqual(decrypt(aliyunKeyEnvelope(dir, owner, csrf, fields), device, csrf, 'venus-aliyun-key-v1'), { aliyun });
});

test('Manager forwards only approved GPT calls, streams replies and attributes token totals', async t => {
    const apiKey = randomUUID();
    const calls = [], usage = [];
    let live = true, reject = false;
    const provider = async (url, options) => {
        calls.push({ url, options, body: JSON.parse(options.body) });
        if (reject) return new Response('sensitive provider error ' + apiKey, { status: 401 });
        if (options.body.includes('"stream":true')) {
            return new Response('data: {"response":{"usage":{"total_tokens":21}}}\n\n', {
                headers: { 'Content-Type': 'text/event-stream', 'X-Private': apiKey },
            });
        }
        return Response.json({ choices: [{message:{content:'ok'}}], usage: { total_tokens: 15 } });
    };
    const server = createServer((req, res) => relayGPT(req, res, owner, { apiKey, models: [{ id: model }] },
        () => live, (_, ok, data, id) => usage.push({ id, ok, tokens: data.usage?.total_tokens }), provider));
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => server.close());
    const call = (path, data) => fetch('http://127.0.0.1:' + server.address().port + '/oauth2/venus-gpt/v1/' + path, {
        method: 'POST', headers: { 'Content-Type': 'application/json', cookie: 'private', authorization: 'untrusted' },
        body: JSON.stringify(data),
    });
    const chat = { model, store: false, stream: false, max_completion_tokens: 100,
        messages: [{ role: 'developer', content: 'instructions' }, { role: 'user', content: 'question' }] };
    const search = { model, store: false, stream: true, instructions: 'system', reasoning: {effort:'high'},
        tools: [{type:'web_search'}], input: [{role:'user',content:[{type:'input_text',text:'question'},
            {type:'input_image',image_url:'data:image/jpeg;base64,QQ=='}]}] };
    assert.equal((await call('other', chat)).status, 404);
    assert.equal((await call('chat/completions', {...chat, model:'unknown'})).status, 400);
    assert.equal((await call('responses', {...search, tools:[{type:'mcp'}]})).status, 400);
    live = false;
    assert.equal((await call('chat/completions', chat)).status, 401);
    assert.equal(calls.length, 0);
    live = true;
    const reply = await call('chat/completions', {...chat, url:'https://invalid.example', previous_response_id:'other'});
    assert.equal((await reply.json()).choices[0].message.content, 'ok');
    assert.equal(calls[0].url, 'https://api.openai.com/v1/chat/completions');
    assert.deepEqual(calls[0].body, chat);
    assert.deepEqual(calls[0].options.headers, { 'Content-Type':'application/json', Authorization:'Bearer ' + apiKey });
    assert.equal(calls[0].options.redirect, 'error');
    const stream = await call('responses', search);
    assert.equal(stream.headers.get('x-private'), null);
    assert.match(stream.headers.get('content-type'), /event-stream/);
    assert.match(await stream.text(), /total_tokens/);
    assert.equal(calls[1].url, 'https://api.openai.com/v1/responses');
    assert.equal(calls[1].body.tool_choice, 'required');
    assert.deepEqual(usage, [{id:owner,ok:true,tokens:15},{id:owner,ok:true,tokens:21}]);
    reject = true;
    const error = await call('chat/completions', chat);
    assert.equal(error.status, 502);
    assert(!(await error.text()).includes(apiKey));
});
