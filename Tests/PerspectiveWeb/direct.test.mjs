import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import { pathToFileURL } from 'node:url';
import { join } from 'node:path';
import { Readable } from 'node:stream';

const source = readFileSync(new URL('../../VenusTools/Tools/perspective/iOS/Views/PerspectiveDomestic.swift', import.meta.url), 'utf8');
const script = source.split('static let bootstrap = #"""')[1].split('"""#')[0];
const url = 'https://example.org/venus_perspective/';
const output = { output: [{ type:'message', content:[{type:'output_text', text:'on phone'}] }] };
function setup(server, native) {
    const window = { fetch:server, webkit:{messageHandlers:{venusDomestic:{postMessage:native}}} };
    runInNewContext(script, {window, location:new URL(url), Headers, Response, Request, URL, crypto,
        TransformStream, TextDecoder, TextEncoder, atob, Uint8Array});
    return (path, data, signal) => window.fetch(url + path, {method:'POST', body:JSON.stringify(data), signal});
}

test('cloud previews, speech and cached chapters never go to Remote', async () => {
    const calls = [], requests = [];
    const call = setup(async path => {
        requests.push(path);
        return Response.json({chapters:['first'], segments:['text']});
    }, async msg => { calls.push(msg); return btoa('audio'); });
    const voice = 'aliyun:flash:demo';
    await call('books/open', {id:'a'});
    await call('books/chapter', {id:'a',chapter:0});
    const audio = await call('books/speech', {id:'a', voice, chapter:0, segment:0});
    assert.equal(await audio.text(), 'audio');
    assert.equal(calls[0].payload.text, 'first。\ntext');
    await call('books/narrate', {voice, lang:'en', preview:true});
    assert.match(calls[1].payload.text,/gentle breeze/);
    await call('books/narrate',{voice, text:'test'});
    assert.equal(calls[2].payload.text, 'test');
    assert.equal(requests.length,2);
    await call('books/speech',{voice:'melo'});
    assert.equal(requests.length,3);
});

test('failure and cancellation never reroute speech through Manager', async () => {
    let requests = 0;
    const abort = new AbortController();
    const call = setup(async () => { ++requests; }, async msg => {
        if (msg.action === 'speech') abort.abort();
        return '';
    });
    await assert.rejects(call('books/narrate',{voice:'aliyun:plus:abc', text:'test'},abort.signal));
    assert.equal(requests,0);
});

test('streamed GPT fallback and listening invoke the phone, then only save the answer', async () => {
    const device = {model:'qwen-test'};
    const data = {error:{code:'VENUS_DEVICE_REQUIRED'}, device};
    const call = setup(async (_, init) => {
        const body = JSON.parse(init.body);
        if (body.action === 'appListen') return Response.json(data,{status:424});
        assert.equal(body.action,'appAsk');
        if (body.deviceOutput) {
            assert.deepEqual(body.deviceOutput,output);
            return Response.json({version:'saved'});
        }
        return new Response('{"type":"start"}\n'+JSON.stringify({type:'error',data})+'\n',
            {headers:{'content-type':'application/x-ndjson'}});
    }, async msg => {
        assert.equal(msg.action,'assistant');
        assert.equal(msg.payload.model,device.model);
        return JSON.stringify(output);
    });
    const stream = await (await call('assistant',{action:'ask'})).text();
    assert.deepEqual(stream.trim().split('\n').map(JSON.parse),[{type:'start'},{type:'done',data:{version:'saved'}}]);
    assert.deepEqual(await (await call('assistant',{action:'listen'})).json(), {answer:'on phone'});
});

const root = process.env.VENUS_REMOTES_TEST_ROOT;
test('installed Manager never invokes Aliyun for App calls and rejects changed or replayed answers', {skip:!root}, async t => {
    const {createAssistant} = await import(pathToFileURL(join(root, 'app/nginx/manager/assistant.ts')));
    const {mkdtempSync, writeFileSync, rmSync} = await import('node:fs');
    const {tmpdir} = await import('node:os');
    const dir = mkdtempSync(join(tmpdir(),'venus-direct-'));
    const configPath = join(dir,'openai.json');
    writeFileSync(configPath,JSON.stringify({apiKey:'test-only-primary'}));
    writeFileSync(join(dir,'alicloud.json'),JSON.stringify({apiKey:'test-only-aliyun'}));
    const providers = [];
    const assistant = createAssistant({configPath,databasePath:':memory:',fetchResponse:async endpoint => {
        providers.push(new URL(endpoint).hostname);
        return new Response('{}',{status:429});
    }});
    t.after(() => { assistant.close(); rmSync(dir,{recursive:true}); });
    async function send(body, actor='a') {
        const request = Readable.from([Buffer.from(JSON.stringify({page:'/reader', ...body}))]);
        request.headers = {'content-type':'application/json','x-venus-assistant-user':actor.repeat(24)};
        return assistant.handle(request);
    }
    const version = (await send({action:'load'})).body.version;
    const ask = {action:'appAsk',question:'test',title:'',pageText:'',selections:[],version};
    const answer = {...ask,deviceOutput:output};
    assert.equal((await send(answer)).status,409);
    const planned = await send(ask);
    assert.equal(planned.status,424);
    assert(!JSON.stringify(planned).includes('test-only'));
    assert.equal((await send({...answer,question:'other'})).status,409);
    assert.equal((await send(answer,'b')).status,409);
    assert.match((await send(answer)).body.turns.at(-1).answerHtml,/on phone/);
    assert.equal((await send(answer)).status,409);
    assert.equal((await send({action:'appListen', phrase:'word', sentence:'a word'})).status,424);
    assert.deepEqual(providers,['api.openai.com','api.openai.com']);
    await send({action:'listen', phrase:'word', sentence:'a word'});
    assert.equal(providers.at(-1),'dashscope.aliyuncs.com');
});
