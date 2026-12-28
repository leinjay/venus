import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { relayWebSearch } from './venus-search.ts';
import { isolatedSearchCall, codexSearch, publicSearchTool } from './codex-search.ts';

const input = { model: 'glm-5.4', query: '上海 天气' };
const source = { type: 'url', title: '天气\n预报', url: 'https://example.org/weather' };
const search = { type: 'web_search_call', status: 'completed', action: { sources: [source, source,
    { ...source, url: 'javascript:alert(1)' }, { ...source, url: 'https://user@host.invalid/' }] } };
const message = { type: 'message', role: 'assistant', status: 'completed',
    content: [{ type: 'output_text', text: '摘要 https://invented.invalid/' }] };
async function fixture(t) {
    const state = {
        active: true, settings: { apiKey: 'test-only', models: ['glm-5.4', 'qwen4-max'] },
        calls: [], meters: [], response: () => Response.json({ status: 'completed', output: [search, message] }),
    };
    const server = createServer((req, res) => relayWebSearch(req, res, 'U000001', () => state.active,
        () => state.settings, (...args) => state.meters.push(args), async (url, options) => {
            state.calls.push({ url, ...options });
            return state.response();
        }, state.codex));
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => server.close());
    state.post = body => fetch('http://127.0.0.1:' + server.address().port, {
        method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body)
    });
    return state;
}

test('only current public keywords reach Bailian and only search actions supply links', async t => {
    const f = await fixture(t);
    const reply = await f.post(input);
    assert.equal(reply.status, 200);
    assert.deepEqual(await reply.json(), { text: message.content[0].text, sources: [{ title: '天气 预报', url: source.url }] });
    assert.equal(f.calls.length, 1);
    const req = f.calls[0], body = JSON.parse(req.body);
    assert.equal(req.url, 'https://dashscope.aliyuncs.com/compatible-mode/v1/responses');
    assert.equal(req.redirect, 'error');
    assert.equal(body.model, 'qwen4-max');
    assert.equal(body.store, false);
    assert.deepEqual(body.input, [{ role: 'user', content: input.query }]);
    assert.deepEqual(body.tools, [{ type: 'web_search' }]);
    assert.equal(body.tool_choice, 'required');
    assert.equal(f.meters[0][4], 'aliyun');
    assert.equal(JSON.stringify(f.meters).includes(input.query), false);
});

test('Codex, unrelated models, private data, extra fields, oversized and expired requests never use quota', async t => {
    const f = await fixture(t);
    for (const body of [{ ...input, model: 'gpt-6.2-sol' }, { ...input, model: 'custom' },
        { ...input, history: [] }, { ...input, query: '138 1234 5678' }, { ...input, query: 'sk-sample' },
        { ...input, query: 'https://example.org' }, { ...input, query: 'x'.repeat(1100) }]) {
        assert.ok((await f.post(body)).status >= 400);
    }
    f.settings.models = [input.model];
    assert.equal((await f.post(input)).status, 503);
    f.active = false;
    assert.equal((await f.post(input)).status, 401);
    assert.equal(f.calls.length, 0);
});

test('incomplete results, missing sources, upstream errors and sign-out cannot yield citations', async t => {
    const f = await fixture(t);
    for (const output of [[message], [search], [{ ...search, status: 'failed' }, message]]) {
        f.response = () => Response.json({ status: 'completed', output });
        assert.deepEqual(await (await f.post(input)).json(), { text: '', sources: [] });
    }
    f.response = () => new Response('private provider details', { status: 500 });
    const failure = await f.post(input);
    assert.equal(failure.status, 502);
    assert.deepEqual(await failure.json(), {});
    f.response = () => { f.active = false; return Response.json({ status: 'completed', output: [search, message] }); };
    assert.equal((await f.post(input)).status, 401);
});

test('only a single empty-argument search on the exact thread and turn can invoke the provider', async () => {
    let calls = 0;
    const search = isolatedSearchCall('thread', 'turn', async () => { calls++; return 'evidence'; });
    const req = { threadId: 'thread', turnId: 'turn', tool: publicSearchTool.name, namespace: null, arguments: {} };
    for (const change of [{threadId:'wrong'}, {turnId:'wrong'}, {namespace:'external'}, {tool:'shell'},
        {tool:'read_file'}, {tool:'read_memory'}, {tool:'mcp'}, {arguments:{url:'https://example.org'}},
        {arguments:{query:'private'}}, {arguments:[]}, {arguments:null}]) {
        await assert.rejects(search({...req,...change}));
    }
    assert.equal(calls, 0);
    const first = search(req);
    await assert.rejects(search(req));
    assert.equal((await first).contentItems[0].text, 'evidence');
    assert.equal(calls, 1);
});

const gpt = { model: 'gpt-6.2-sol', query: '上海 天气' };
test('managed GPT uses a one-shot thread and selects only provider-backed source numbers', async t => {
    const f = await fixture(t);
    const models = [gpt.model];
    let captured;
    f.codex = codexSearch({codex:{models, executable:'fixture'},runtime:{},models:[{id:gpt.model,efforts:['low']}]}, {
        async oneShot(request) {
            captured = request;
            const data = JSON.parse(await request.publicSearch());
            assert.equal(data.sources[0].url, source.url);
            return {text:'[1,1]'};
        }
    });
    for (const data of [input,{...gpt,model:'gpt-6.3-astra'},{...gpt,history:[]},{...gpt,tools:[]}]) {
        assert.ok((await f.post(data)).status >= 400);
    }
    assert.equal(f.calls.length, 0);
    const response = await f.post(gpt);
    assert.equal(response.status, 200);
    assert.deepEqual((await response.json()).sources, [{title:'天气 预报',url:source.url}]);
    assert.equal(f.calls.length,1);
    assert.equal(captured.prompt,gpt.query);
    assert.equal(captured.model,gpt.model);
    assert.equal(captured.images,undefined);
    assert.equal(captured.history,undefined);
    assert.equal(JSON.stringify(captured).includes('test-only'),false);
});

test('Codex cannot fabricate retrieval, substitute links, or search after sign-out', async t => {
    const f = await fixture(t);
    f.codex = { models:[gpt.model], run:async()=>({text:'[1]'}) };
    assert.deepEqual((await (await f.post(gpt)).json()).sources, []);
    assert.equal(f.calls.length,0);
    for (const text of ['["https://invented.invalid"]','[0]','[2]','not-json']) {
        f.codex.run = async (_, __, ___, lookup) => { await lookup(); return {text}; };
        assert.equal((await f.post(gpt)).status,502);
    }
    const before = f.calls.length;
    f.codex.run = async (_, __, ___, lookup) => { f.active = false; await lookup(); };
    assert.equal((await f.post(gpt)).status,401);
    assert.equal(f.calls.length,before);
});
