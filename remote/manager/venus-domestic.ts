import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { once } from 'node:events';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { enabledPurpose, readPolicy, tencentSettings } from './ai-policy.ts';
import { parseAliyunConfig } from './aliyun-config.ts';

type Provider = { apiKey:string; models:string[] };
type Settings = Provider & { tencent?:Provider };
const endpoints = {
    aliyun: 'https://dashscope.aliyuncs.com/compatible-mode/v1/',
    tencent: 'https://tokenhub.tencentmaas.com/v1/',
};
type Meter = (headers:Headers, ok:boolean, data:unknown, account:string, provider:keyof typeof endpoints) => void;
const routes = new Map([
    ['/oauth2/venus-domestic/v1/chat/completions','chat/completions'],
    ['/oauth2/venus-domestic/v1/responses','responses'],
]);
const effort = new Set(['none','low','medium','high','xhigh','max']);

export function domesticSettings(folder:string):Settings|undefined {
    const policy = readPolicy(folder);
    if (!enabledPurpose(policy,'venusDomesticChat') || policy?.purposes.venusDomesticChat.access !== 'manager') return;
    try {
        const {aliyun} = policy.sources;
        const chat = policy.purposes.venusDomesticChat;
        const apiKey = parseAliyunConfig(readFileSync(join(folder,aliyun.credentialFile),'utf8')).apiKey;
        return {apiKey,models:chat.models ?? aliyun.chatModels,tencent:tencentSettings(policy,folder)};
    } catch { /* An unavailable credential disables this route. */ }
}

export function createDomesticLimiter(perAccount=4,total=16) {
    const active = new Map<string,number>();
    let count = 0;
    return (account:string) => {
        if (count>=total || (active.get(account)??0)>=perAccount) return;
        active.set(account,(active.get(account)??0)+1); count++;
        let released=false;
        return () => {
            if (released) return;
            released=true; count--;
            const left=active.get(account)!-1;
            if (left) active.set(account,left); else active.delete(account);
        };
    };
}

function check(value:unknown):asserts value {
    if (!value) throw Error('Invalid domestic model request');
}
function object(value:unknown):asserts value is Record<string,unknown> {
    check(value && typeof value==='object' && !Array.isArray(value));
}
function text(value:unknown,limit=200000) {
    check(typeof value==='string' && value.length<=limit);
    return value;
}
function image(value:unknown) {
    check(typeof value==='string' && /^data:image\/jpeg;base64,[A-Za-z0-9+/]+={0,2}$/.test(value));
    return value;
}
function content(value:unknown,responses:boolean) {
    if (!responses && typeof value==='string') return text(value);
    check(Array.isArray(value) && value.length>=1 && value.length<=12);
    return value.map(part => {
        object(part);
        if (part.type===(responses?'input_text':'text')) return {type:part.type,text:text(part.text)};
        check(part.type===(responses?'input_image':'image_url'));
        if (responses) return {type:'input_image',image_url:image(part.image_url),
            ...(part.detail==='auto'?{detail:'auto'}:{})};
        object(part.image_url);
        return {type:'image_url',image_url:{url:image(part.image_url.url)}};
    });
}
function integer(value:unknown,min:number,max:number) {
    check(typeof value==='number' && Number.isSafeInteger(value) && value>=min && value<=max);
    return value;
}
function fraction(value:unknown,min:number,max:number) {
    check(typeof value==='number' && Number.isFinite(value) && value>=min && value<=max);
    return value;
}

export function domesticBody(input:unknown,path:string,models:string[]) {
    object(input);
    check(typeof input.model==='string' && models.includes(input.model) && typeof input.stream==='boolean');
    const body:Record<string,unknown>={model:input.model,stream:input.stream};
    if (path==='responses') {
        check(input.store===false && typeof input.instructions==='string' &&
            Array.isArray(input.input) && input.input.length===1);
        const message=input.input[0]; object(message); check(message.role==='user');
        body.store=false;
        body.instructions=text(input.instructions);
        body.input=[{role:'user',content:content(message.content,true)}];
        if (input.max_output_tokens!==undefined) body.max_output_tokens=integer(input.max_output_tokens,1,131072);
        if (input.reasoning!==undefined) {
            object(input.reasoning);
            check(typeof input.reasoning.effort==='string' && effort.has(input.reasoning.effort));
            body.reasoning={effort:input.reasoning.effort};
        }
        if (input.tools!==undefined) {
            check(input.model==='qwen4-max' && Array.isArray(input.tools) && input.tools.length===1 &&
                input.tools[0]?.type==='web_search' && input.tool_choice==='required');
            body.tools=[{type:'web_search'}]; body.tool_choice='required';
        }
    } else {
        check(path==='chat/completions' && Array.isArray(input.messages) && input.messages.length===2);
        const [system,user]=input.messages as unknown[];
        object(system); object(user);
        check(system.role==='system' && user.role==='user');
        body.messages=[{role:'system',content:text(system.content)},{role:'user',content:content(user.content,false)}];
        if (input.stream===true && input.stream_options!==undefined) {
            object(input.stream_options); check(input.stream_options.include_usage===true);
            body.stream_options={include_usage:true};
        }
        if (input.enable_thinking!==undefined) { check(typeof input.enable_thinking==='boolean'); body.enable_thinking=input.enable_thinking; }
        if (input.reasoning_effort!==undefined) {
            const hy4 = input.model==='hy4' || input.model==='hy4-flash';
            check(typeof input.reasoning_effort==='string' &&
                (effort.has(input.reasoning_effort) || (hy4 && input.reasoning_effort==='no_think')));
            body.reasoning_effort=input.reasoning_effort;
        }
        for (const field of ['max_tokens','max_completion_tokens'] as const)
            if (input[field]!==undefined) body[field]=integer(input[field],1,131072);
        if (input.temperature!==undefined) body.temperature=fraction(input.temperature,0,2);
        if (input.top_p!==undefined) body.top_p=fraction(input.top_p,0,1);
        if (input.stop!==undefined) {
            check(Array.isArray(input.stop) && input.stop.length<=8);
            body.stop=input.stop.map(v=>text(v,200));
        }
        if (input.response_format!==undefined) {
            object(input.response_format); check(input.response_format.type==='json_object');
            body.response_format={type:'json_object'};
        }
    }
    return body;
}

export async function relayDomestic(req:IncomingMessage,res:ServerResponse,account:string,
    settings:Settings|undefined,valid:()=>boolean,meter:Meter,provider:typeof fetch=fetch) {
    const fail=(status:number,code='DOMESTIC_UNAVAILABLE') => {
        if (!res.headersSent) res.writeHead(status,{'Content-Type':'application/json','Cache-Control':'private, no-store'})
            .end(JSON.stringify({error:{code}}));
        else res.destroy();
    };
    const path=routes.get(req.url??'');
    if (!path) return fail(404);
    if (req.method!=='POST' || req.headers['content-type']!=='application/json') return fail(400);
    if (!settings) return fail(503);
    const chunks:Buffer[]=[];
    let size=0;
    for await (const chunk of req) {
        size+=chunk.length;
        if (size>16*1024*1024) return fail(413);
        chunks.push(chunk);
    }
    if (!valid()) return fail(401);
    let body:Record<string,unknown>;
    let source:keyof typeof endpoints = 'aliyun';
    let target = settings;
    try {
        const input = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        if (settings.tencent?.models.includes(input?.model)) {
            source = 'tencent';
            target = settings.tencent;
        }
        body = domesticBody(input,path,target.models);
        if (source === 'tencent' && path === 'chat/completions' && input.model.startsWith('deepseek-') &&
            body.reasoning_effort === 'none') {
            delete body.reasoning_effort;
            body.thinking = {type:'disabled'};
        }
    }
    catch { return fail(400); }
    const cancel=new AbortController();
    res.once('close',()=>{if (!res.writableFinished) cancel.abort();});
    const signal=AbortSignal.any([cancel.signal,AbortSignal.timeout(120000)]);
    let upstream:Response|undefined;
    let usage:unknown;
    let ok=false;
    try {
        upstream=await provider(endpoints[source]+path,{method:'POST',redirect:'error',signal,
            headers:{'Content-Type':'application/json',Authorization:'Bearer '+target.apiKey},
            body:JSON.stringify(body)});
        if (!valid()) { await upstream.body?.cancel(); return fail(401); }
        if (!upstream.ok || !upstream.body) {
            await upstream.body?.cancel();
            return fail(upstream.status===429?429:502,upstream.status===429?'DOMESTIC_RATE_LIMITED':'DOMESTIC_UNAVAILABLE');
        }
        const streaming=upstream.headers.get('content-type')?.startsWith('text/event-stream')===true;
        const type=streaming?'text/event-stream':'application/json';
        res.writeHead(200,{'Content-Type':type,'Cache-Control':'private, no-store','X-Accel-Buffering':'no'});
        const decoder=new TextDecoder();
        let pending='',received=0;
        const inspect=(line:string) => {
            if (!line.startsWith('data:')) return;
            try {
                const item=JSON.parse(line.slice(5));
                if (item?.usage) usage={usage:item.usage};
                if (item?.response?.usage) usage={usage:item.response.usage};
            } catch { /* Ignore partial or terminal stream events. */ }
        };
        for await (const chunk of upstream.body) {
            if (!valid()) throw Error('Domestic session expired');
            received+=chunk.byteLength;
            if (received>2_000_000) throw Error('Domestic response too large');
            const value=decoder.decode(chunk,{stream:true});
            if (streaming) {
                pending+=value;
                const lines=pending.split('\n'); pending=lines.pop()??'';
                for (const line of lines) inspect(line.trimEnd());
                if (pending.length>64000) pending='';
            } else pending+=value;
            if (!res.write(chunk)) await once(res,'drain',{signal});
        }
        if (streaming) inspect((pending+decoder.decode()).trimEnd());
        else {
            try { const item=JSON.parse(pending+decoder.decode()); if (item?.usage) usage={usage:item.usage}; }
            catch { /* The client validates provider JSON. */ }
        }
        ok=true;
        res.end();
    } catch {
        fail(502);
    } finally {
        if (upstream) meter(upstream.headers,ok,usage,account,source);
    }
}
