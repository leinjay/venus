// Each purpose owns its history. The worker budget belongs to the Codex source.
export type PoolOptions = {
    maxConcurrent:number; idleSeconds:number; maxQueue:number; queueTimeoutSeconds:number;
};
export type Sandbox = { process:'shared'; profile:'isolated'; proxyPort:number | null };
export type SessionOptions = {
    scope:'account'|'purpose'; splitByModel:boolean; period:'daily'|'weekly'|'monthly';
    timeZone:string; historyTurns:number;
};
export type Runtime = {
    session:SessionOptions; timeoutSeconds:number; pool:PoolOptions; sandbox:Sandbox;
};
export const defaultPool:PoolOptions = {maxConcurrent:4,idleSeconds:300,maxQueue:8,queueTimeoutSeconds:10};
export const defaultSandbox:Sandbox = {process:'shared',profile:'isolated',proxyPort:7890};
export const defaultSession:SessionOptions = {
    scope:'account',splitByModel:false,period:'weekly',timeZone:'Asia/Shanghai',historyTurns:12,
};
function check(ok:unknown, field:string) {
    if (!ok) throw new Error('Invalid ai_model.json '+field);
}
function int(n:number, min:number, max:number, name:string) {
    check(Number.isSafeInteger(n) && n>=min && n<=max,name);
}
function options<T extends object>(defaults:T, value:unknown, name:string):T {
    if (value === undefined) return {...defaults};
    check(value && typeof value==='object' && !Array.isArray(value) &&
        Object.keys(value).every(k=>Object.hasOwn(defaults,k)),name);
    return Object.assign({},defaults,value);
}
export function runtimePolicy(codex:{pool?:PoolOptions;sandbox?:Sandbox},
    purpose:{session?:SessionOptions;timeoutSeconds?:number}, key:string):Runtime {
    const pool = options(defaultPool,codex.pool,'codex.pool');
    int(pool.maxConcurrent,1,8,'pool.maxConcurrent');
    int(pool.idleSeconds,0,3600,'pool.idleSeconds');
    int(pool.maxQueue,0,64,'pool.maxQueue');
    int(pool.queueTimeoutSeconds,1,60,'pool.queueTimeoutSeconds');
    const sandbox = options(defaultSandbox,codex.sandbox,'codex.sandbox');
    check(sandbox.process==='shared','sandbox.process');
    check(sandbox.profile==='isolated','sandbox.profile');
    if (sandbox.proxyPort!==null) int(sandbox.proxyPort,1,65535,'sandbox.proxyPort');
    const job = key.startsWith('dagu');
    const scope = job ? 'purpose' : 'account';
    const session = options<SessionOptions>({...defaultSession,scope,historyTurns:job ? 2 : 12},purpose.session,key+'.session');
    check(session.scope===scope && typeof session.splitByModel==='boolean',key+'.session.scope');
    check(['daily','weekly','monthly'].includes(session.period),key+'.session.period');
    check(typeof session.timeZone==='string' && /^[a-zA-Z_+/-]{1,64}$/.test(session.timeZone),key+'.session.timeZone');
    try { new Intl.DateTimeFormat('en',{timeZone:session.timeZone}); }
    catch { throw new Error('Invalid ai_model.json '+key+'.session.timeZone'); }
    int(session.historyTurns,0,50,key+'.session.historyTurns');
    const timeoutSeconds = purpose.timeoutSeconds === undefined ? (job ? 300 : 120) : purpose.timeoutSeconds;
    int(timeoutSeconds,1,job ? 300 : 120,key+'.timeoutSeconds');
    return {pool,sandbox,session,timeoutSeconds};
}

export function periodKey(now:Date, session:SessionOptions) {
    const parts = new Intl.DateTimeFormat('en-CA',{timeZone:session.timeZone,year:'numeric',month:'2-digit',day:'2-digit'})
        .formatToParts(now);
    const part = (name:string) => parts.find(p=>p.type===name)!.value;
    const y = part('year'), m = part('month'), d = part('day');
    if (session.period==='daily') return y+'-'+m+'-'+d;
    if (session.period==='monthly') return y+'-'+m;
    const date = new Date(Date.UTC(+y,+m-1,+d));
    date.setUTCDate(date.getUTCDate()+4-(date.getUTCDay() || 7));
    const year = date.getUTCFullYear();
    return year+'-W'+String(Math.ceil(((date.getTime()-Date.UTC(year,0,1))/86400000+1)/7)).padStart(2,'0');
}
