import { memoryPolicy, type MemoryPolicy } from './memory-policy.ts';
import { runtimePolicy, type PoolOptions, type Sandbox, type SessionOptions } from './ai-runtime.ts';
import { readFileSync } from 'node:fs';
import { isAbsolute, join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const aiFolder = fileURLToPath(new URL('../../../config/nginx-manager/', import.meta.url));
export type Model = { id: string; efforts: string[]; search: boolean; fast?: boolean };
type Source = 'openai' | 'aliyun' | 'codex';
type Purpose = { enabled: boolean; fast?:boolean; searchEffort?:string; source: Source; model?: string; effort?: string; access?: 'device'|'manager'; session?:SessionOptions; timeoutSeconds?:number; models?: string[]; defaultModel?: string; weeklyConversation?: boolean };
export type Policy = {
    memory:MemoryPolicy;
    enabled: boolean;
    sources: {
        openai: { enabled: boolean; credentialFile: 'openai.json'; models: Model[] };
        aliyun: { enabled: boolean; credentialFile: 'alicloud.json'; model: string; chatModels: string[]; transcriptionModels: string[] };
        tencent?: { enabled: boolean; credentialFile: 'tencentcloud.json'; chatModels: string[] };
        codex: { enabled: boolean; executable: string; models: string[]; efforts?: string[]; fastModels?: string[]; pool?:PoolOptions; sandbox?:Sandbox; effort?: string; serviceTier?: 'standard'; weeklySessions?: boolean };
    };
    purposes: Record<'venusWebSearch' | 'memorySummary' | 'assistant' | 'listen' | 'daguRecommendations' | 'daguTranslation' | 'cloudVoice' | 'venusDomesticChat' | 'venusTranscription' | 'venusGPTChat', Purpose> & {
        venusDomesticChat: Purpose & { tencentModels?: string[] };
    };
};
function check(value: unknown, name: string): asserts value {
    if (!value) throw new Error('Invalid ai_model.json ' + name);
}
export function parsePolicy(raw:string, memoryRaw?:string):Policy {
    const p = JSON.parse(raw.replace(/^\uFEFF/, ''));
    check(typeof p?.enabled === 'boolean', 'enabled');
    const s = p.sources, u = p.purposes;
    check(s && u, 'sources and purposes');
    for (const [key, purpose] of Object.entries(u)) {
        check(purpose && typeof purpose === 'object' && !('fallback' in purpose) && !('fallbackAccess' in purpose), key+'.source');
    }
    if (memoryRaw!==undefined) {
        const memory=JSON.parse(memoryRaw.replace(/^\uFEFF/,''));
        check(memory?.longTerm && memory.scenes, 'ai_memory.json');
        for (const key of ['daguRecommendations','daguTranslation']) {
            const job=memory.jobs?.[key];
            if(job) {
                const {desc,...settings}=job;
                u[key].session=settings;
            }
        }
        const summary=u.memorySummary;
        check(!memory.longTerm.enabled || summary,'memorySummary');
        if (summary) {
            check(summary.source==='codex' && summary.access==='manager' && typeof summary.enabled==='boolean','memorySummary');
            Object.assign(memory.longTerm,{model:summary.model,effort:summary.effort});
            if(!summary.enabled) memory.longTerm.enabled=false;
        }
        p.memory=memory;
    }
    for (const key of ['openai','aliyun','codex']) check(typeof s[key]?.enabled === 'boolean', 'sources.' + key);
    check(s.openai.credentialFile === 'openai.json' && s.aliyun.credentialFile === 'alicloud.json', 'credentialFile');
    check(Array.isArray(s.openai.models) && s.openai.models.length > 0 && s.openai.models.length <= 100, 'models');
    const ids = new Set<string>();
    const efforts = ['none','low','medium','high','xhigh','max'];
    s.openai.models = s.openai.models.map((m: Model) => {
        check(typeof m?.id === 'string' && /^[\w.:-]{1,128}$/.test(m.id) && !/^qwen|^codex:|sk-/i.test(m.id) && !ids.has(m.id), 'model id');
        ids.add(m.id);
        check(Array.isArray(m.efforts) && m.efforts.every(x => efforts.includes(x)) && new Set(m.efforts).size === m.efforts.length && typeof m.search === 'boolean', 'model options');
        check(m.fast === undefined || typeof m.fast === 'boolean', 'model.fast');
        return { id:m.id, efforts:m.efforts, search:m.search, fast:m.fast === true };
    });
    check(typeof s.aliyun.model === 'string' && /^qwen[\w.-]{1,60}$/.test(s.aliyun.model), 'aliyun.model');
    check(isAbsolute(s.codex.executable) && Array.isArray(s.codex.models) && s.codex.models.length > 0 &&
        s.codex.models.every((v: unknown) => typeof v === 'string' && /^[a-z0-9][a-z0-9._-]{0,99}$/i.test(v)) &&
        !s.codex.models.some((id:string)=>/astra/i.test(id)) && new Set(s.codex.models).size===s.codex.models.length &&
        (s.codex.effort === undefined || efforts.includes(s.codex.effort)) &&
        (s.codex.serviceTier === undefined || s.codex.serviceTier === 'standard') &&
        (s.codex.weeklySessions === undefined || s.codex.weeklySessions === true), 'codex');
    for (const key of ['chatModels','transcriptionModels']) {
        check(Array.isArray(s.aliyun[key]) && s.aliyun[key].length > 0 &&
            s.aliyun[key].every((v: unknown) => typeof v === 'string' && /^[a-z0-9][a-z0-9.-]{1,80}$/i.test(v)) &&
            new Set(s.aliyun[key]).size === s.aliyun[key].length, 'aliyun.' + key);
    }
    if (s.tencent !== undefined) {
        const models = s.tencent?.chatModels;
        check(typeof s.tencent?.enabled === 'boolean' && s.tencent.credentialFile === 'tencentcloud.json' &&
            Array.isArray(models) && models.length > 0 && models.length <= 100 &&
            models.every((id: unknown) => typeof id === 'string' && /^[a-z0-9][a-z0-9.-]{1,80}$/.test(id) &&
                !s.aliyun.chatModels.includes(id)) && new Set(models).size === models.length, 'sources.tencent');
    }
    const tencentModels = u.venusDomesticChat?.tencentModels;
    if (tencentModels !== undefined) {
        check(Array.isArray(tencentModels) && tencentModels.length > 0 &&
            tencentModels.every((id: unknown) => s.tencent?.chatModels.includes(id)) &&
            new Set(tencentModels).size === tencentModels.length, 'venusDomesticChat.tencentModels');
    }
    if (u.venusWebSearch!==undefined) {
        const search=u.venusWebSearch;
        check(search.source==='codex' && search.access==='manager' && typeof search.enabled==='boolean' &&
            s.codex.models.includes(search.model) && !/astra/i.test(search.model) &&
            (s.codex.efforts??efforts).includes(search.effort), 'venusWebSearch');
    }
    for (const key of ['assistant','listen','daguRecommendations','daguTranslation','cloudVoice',
        'venusDomesticChat','venusTranscription','venusGPTChat']) {
        const x = u[key];
        check(typeof x?.enabled === 'boolean' && ['openai','aliyun','codex'].includes(x.source), key);
        const device = key === 'venusTranscription';
        if (x.access === undefined) x.access = device ? 'device' : 'manager';
        check(x.access === (device ? 'device' : 'manager'),key+'.access');
        if ((key === 'assistant' || key === 'listen') && x.source === 'codex') {
            check(typeof x.model === 'string' && x.models === undefined, key+'.model');
        }
        if (x.source==='codex' && key!=='venusGPTChat' && x.models!==undefined) {
            check(x.model===undefined,key+'.model');
        }
        if (key.startsWith('dagu') || key === 'venusGPTChat') runtimePolicy(s.codex,x,key);
        else check(x.session === undefined && x.timeoutSeconds === undefined,key+'.runtime');
        check(x.model === undefined || (x.source === 'codex' ? s.codex.models.includes(x.model) :
            x.source === 'openai' ? ids.has(x.model) : x.model === s.aliyun.model), key + '.model');
        check(x.effort === undefined || efforts.includes(x.effort), key + '.effort');
        if (x.models !== undefined) {
            const allowed: string[] = x.source === 'aliyun' ?
                (key === 'venusTranscription' ? s.aliyun.transcriptionModels : s.aliyun.chatModels) :
                x.source === 'openai' ? [...ids] : s.codex.models;
            check(Array.isArray(x.models) && x.models.length > 0 &&
                x.models.every((v: unknown) => typeof v === 'string' && allowed.includes(v)) &&
                new Set(x.models).size === x.models.length, key + '.models');
        }
    }
    if (s.codex.efforts !== undefined) check(Array.isArray(s.codex.efforts) && s.codex.efforts.length &&
        s.codex.efforts.every((v:string) => efforts.includes(v)), 'codex.efforts');
    if (s.codex.fastModels !== undefined) check(Array.isArray(s.codex.fastModels) &&
        s.codex.fastModels.every((v:string) => s.codex.models.includes(v)), 'codex.fastModels');
    const allowedEfforts=s.codex.efforts??efforts;
    check(s.codex.effort===undefined || allowedEfforts.includes(s.codex.effort),'codex.effort');
    for (const [key,x] of Object.entries(u) as [string,Purpose][]) {
        if (x.fast!==undefined) check(x.source==='codex' && typeof x.fast==='boolean',key+'.fast');
        if (x.searchEffort!==undefined) check(key==='venusGPTChat' && x.source==='codex' &&
            allowedEfforts.includes(x.searchEffort),key+'.searchEffort');
        if (x.source!=='codex') continue;
        check(x.effort===undefined || allowedEfforts.includes(x.effort),key+'.effort');
        const selected=x.model?[x.model]:x.models??s.codex.models;
        if (x.fast) check(selected.every((id:string)=>s.codex.fastModels?.includes(id)),key+'.fast');
        if (key==='memorySummary') check(s.codex.models.includes(x.model) && allowedEfforts.includes(x.effort),key);
    }
    check(u.cloudVoice.source==='aliyun','cloudVoice');
    check(u.venusGPTChat.model===undefined && ['codex','openai'].includes(u.venusGPTChat.source) && (u.venusGPTChat.weeklyConversation === undefined || u.venusGPTChat.weeklyConversation === true) &&
        u.venusGPTChat.models?.every((id: string) => /^gpt-6(?:[.-]|$)/.test(id) && !/astra/i.test(id)) &&
        u.venusGPTChat.models?.includes(u.venusGPTChat.defaultModel), 'venusGPTChat');
    check(u.venusDomesticChat.source === 'aliyun' && u.venusTranscription.source === 'aliyun', 'venus domestic');
    p.memory = memoryPolicy(p.memory,s.codex.models,s.codex.efforts,s.codex.fastModels);
    if (!s.codex.enabled && p.memory.sceneSummary) p.memory.sceneSummary.enabled=false;
    if (!s.codex.enabled && p.memory.compaction) p.memory.compaction.enabled=false;
    delete u.mobile; // Legacy alias only. Never authorize credential delivery through it.
    return p;
}
export function venusModels(policy: Policy): Model[] {
    const {source, models, defaultModel} = policy.purposes.venusGPTChat;
    const {codex, openai} = policy.sources;
    return [defaultModel!, ...models!.filter(id => id !== defaultModel)].map(id =>
        source === 'codex' ? {id, efforts:codex.efforts ?? ['medium'], fast:!!codex.fastModels?.includes(id), search:false}
            : openai.models.find(model => model.id === id)!);
}
export function readPolicy(folder = aiFolder): Policy | undefined {
    try { return parsePolicy(readFileSync(join(folder,'ai_model.json'),'utf8'), readFileSync(join(folder,'ai_memory.json'),'utf8')); }
    catch { return undefined; }
}
export function enabledPurpose(policy: Policy | undefined, key: keyof Policy['purposes']) {
    const purpose = policy?.purposes[key];
    return !!(policy?.enabled && purpose?.enabled && policy.sources[purpose.source].enabled);
}
export function allowDeviceKey(policy: Policy | undefined) {
    return policy?.purposes.venusDomesticChat.access === 'manager' && policy.purposes.venusTranscription.access === 'device' &&
        enabledPurpose(policy, 'venusDomesticChat') && enabledPurpose(policy, 'venusTranscription') && !!policy?.sources.aliyun.enabled;
}

export function tencentSettings(policy: Policy, folder: string) {
    const source = policy.sources.tencent;
    const models = policy.purposes.venusDomesticChat.tencentModels;
    if (!source?.enabled || !models?.length) return;
    try {
        const key = JSON.parse(readFileSync(join(folder,source.credentialFile),'utf8')).apiKey;
        if (typeof key === 'string' && /^[\x21-\x7e]{8,1024}$/.test(key.trim())) return {apiKey:key.trim(),models};
    } catch { /* A missing or invalid Tencent credential disables only its models. */ }
}

export function domesticCatalog(policy: Policy, folder: string) {
    const chat = policy.purposes.venusDomesticChat;
    if (!enabledPurpose(policy, 'venusDomesticChat')) return {domesticModels:[]};
    const aliyun = chat.models ?? policy.sources.aliyun.chatModels;
    const tencentModels = tencentSettings(policy,folder)?.models;
    return {domesticModels:[...aliyun, ...tencentModels ?? []], tencentModels};
}
