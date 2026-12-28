import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { once } from 'node:events';
import { relayWebSearch } from './venus-search.ts';
import { verifiedSources } from './codex-search.ts';

const source = { title: '天气预报', url: 'https://example.org/weather', ref_id: 'turn0search0' };
async function fixture(t) {
    const state = { active: true, calls: [], provider: {
        gptModels: ['gpt-6.2-sol'], domesticModels: ['qwen4-max'],
        async run(query, signal, progress) {
            state.calls.push({ query, signal });
            progress?.({ stage:'searching' });
            progress?.({ stage:'sources', count:1 });
            return { text:'已核实天气', sources:[{ title:source.title, url:source.url }] };
        },
    } };
    const server = createServer((req,res) => relayWebSearch(req,res,'U000001',()=>state.active,()=>state.provider));
    server.listen(0,'127.0.0.1');
    await once(server,'listening');
    t.after(()=>server.close());
    state.post = (path, body, accept='application/json') => fetch('http://127.0.0.1:'+server.address().port+path,{
        method:'POST',headers:{'Content-Type':'application/json',Accept:accept},body:JSON.stringify(body),
    });
    return state;
}

test('GPT and domestic models both use Codex search and require public keywords', async t => {
    const f=await fixture(t);
    for (const [path,model] of [['/oauth2/venus-gpt/v1/web-search','gpt-6.2-sol'],
        ['/oauth2/venus-search/v1','qwen4-max']]) {
        const response=await f.post(path,{model,query:'西安 天气'});
        assert.equal(response.status,200);
        assert.deepEqual(await response.json(),{text:'已核实天气',sources:[{title:source.title,url:source.url}]});
    }
    assert.deepEqual(f.calls.map(x=>x.query),['西安 天气','西安 天气']);
    assert.ok(f.calls.every(x=>x.signal instanceof AbortSignal));
    for (const body of [{model:'gpt-6.2-sol',query:'我的任务'},
        {model:'gpt-6.2-sol',query:'sk-sample'},{model:'gpt-6.2-sol',query:'https://example.org'},
        {model:'gpt-6.2-sol',query:'西安 天气',history:[]}]) {
        assert.ok((await f.post('/oauth2/venus-gpt/v1/web-search',body)).status>=400);
    }
    assert.equal((await f.post('/oauth2/venus-search/v1',{model:'gpt-6.2-sol',query:'西安 天气'})).status,403);
    assert.equal((await f.post('/oauth2/venus-gpt/v1/web-search',{model:'qwen4-max',query:'西安 天气'})).status,403);
    assert.equal(f.calls.length,2);
});

test('stream sends actual search stages and a completed sourced answer', async t => {
    const f=await fixture(t);
    const response=await f.post('/oauth2/venus-gpt/v1/web-search',
        {model:'gpt-6.2-sol',query:'西安 天气'},'text/event-stream');
    assert.equal(response.status,200);
    assert.equal(response.headers.get('content-type'),'text/event-stream');
    const events=(await response.text()).split('\n\n').filter(Boolean).map(x=>JSON.parse(x.slice(6)));
    assert.deepEqual(events.map(x=>x.type),['start','progress','progress','complete']);
    assert.equal(events[1].stage,'searching');
    assert.equal(events[2].count,1);
    assert.equal(events[3].sources[0].url,source.url);
});

test('expired session, disabled service, and search errors return no answer', async t => {
    const f=await fixture(t);
    f.active=false;
    assert.equal((await f.post('/oauth2/venus-search/v1',{model:'qwen4-max',query:'西安 天气'})).status,401);
    f.active=true;
    f.provider=undefined;
    assert.equal((await f.post('/oauth2/venus-search/v1',{model:'qwen4-max',query:'西安 天气'})).status,503);
    f.provider={gptModels:['gpt-6.2-sol'],domesticModels:[],run:async()=>{throw new Error('private failure')}};
    const result=await f.post('/oauth2/venus-gpt/v1/web-search',{model:'gpt-6.2-sol',query:'西安 天气'});
    assert.equal(result.status,502);
    assert.deepEqual(await result.json(),{});
});

test('only structured Codex search results can become source links', () => {
    const results=[source,source,{title:'bad',url:'javascript:alert(1)'},{title:'bad',url:'https://user@bad.invalid/'},
        {title:'other',url:'https://example.net/other',ref_id:'turn0search1'}];
    assert.deepEqual(verifiedSources(results,'天气 citeturn0search1'),[
        {title:'other',url:'https://example.net/other'},
        {title:source.title,url:source.url},
    ]);
    assert.equal(JSON.stringify(verifiedSources([], 'https://invented.invalid/')).includes('invented.invalid'),false);
});
