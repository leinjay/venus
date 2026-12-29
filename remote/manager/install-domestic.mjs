// Add the Manager domestic text relay to an existing Venus Remotes installation.
// Keep the private model configuration and unrelated gateway routes intact.
import { existsSync, readFileSync, renameSync, statSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';

if (!process.argv[2]) throw new Error('Usage: node install-domestic.mjs <venus-remotes directory>');
const root=resolve(process.argv[2]);
const files={
    relay:join(root,'app/nginx/manager/venus-domestic.ts'),
    policy:join(root,'app/nginx/manager/ai-policy.ts'),
    gateway:join(root,'app/nginx/auth/gateway.mjs'),
    nginx:join(root,'config/nginx/auth_local.conf'),
    model:join(root,'config/nginx-manager/ai_model.json'),
};
const read=file=>readFileSync(file,'utf8');
function replace(text,before,after) {
    if (text.includes(after)) return text;
    if (text.split(before).length!==2) throw new Error('Incompatible Manager version near '+before.slice(0,35));
    return text.replace(before,after);
}
for (const key of ['policy','gateway','nginx','model'])
    if (!existsSync(files[key])) throw new Error('Missing '+key+' in destination');

let policy=read(files.policy);
policy=replace(policy,"const device = key === 'venusDomesticChat' || key === 'venusTranscription';",
    "const device = key === 'venusTranscription';");
policy=replace(policy,"policy?.purposes.venusDomesticChat.access === 'device' && policy.purposes.venusTranscription.access === 'device'",
    "policy?.purposes.venusDomesticChat.access === 'manager' && policy.purposes.venusTranscription.access === 'device'");
if (!policy.includes('export function domesticCatalog(')) {
    const template=read(new URL('ai-policy.ts',import.meta.url));
    policy=replace(policy,"        aliyun: { enabled: boolean; credentialFile: 'alicloud.json'; model: string; chatModels: string[]; transcriptionModels: string[] };",
        "        aliyun: { enabled: boolean; credentialFile: 'alicloud.json'; model: string; chatModels: string[]; transcriptionModels: string[] };\n"+
        "        tencent?: { enabled: boolean; credentialFile: 'tencentcloud.json'; chatModels: string[] };");
    policy=replace(policy, "    if (u.venusWebSearch!==undefined) {",
        template.slice(template.indexOf('    if (s.tencent !== undefined)'),template.indexOf('    if (u.venusWebSearch!==undefined)'))+
        "    if (u.venusWebSearch!==undefined) {");
    policy=replace(policy, "'venusGPTChat', Purpose>;",
        "'venusGPTChat', Purpose> & { venusDomesticChat: Purpose & { tencentModels?: string[] } };");
    policy+=template.slice(template.indexOf('export function tencentSettings('));
}

let gateway=read(files.gateway);
if (!gateway.includes("import { createDomesticLimiter, domesticSettings, relayDomestic }"))
    gateway=replace(gateway,"import { relayGPT } from '../manager/venus-gpt.ts';",
        "import { relayGPT } from '../manager/venus-gpt.ts';\n"+
        "import { createDomesticLimiter, domesticSettings, relayDomestic } from '../manager/venus-domestic.ts';");
if (!gateway.includes('    const domesticLimit = createRateLimiter(120);'))
    gateway=replace(gateway,'    const gptLimit = createRateLimiter(120);',
        '    const gptLimit = createRateLimiter(120);\n'+
        '    const domesticLimit = createRateLimiter(120);\n'+
        '    const domesticSlots = createDomesticLimiter();');
const route=`        if (path.startsWith('/oauth2/venus-domestic/v1/')) {
            const user = currentUser(id, origin);
            if (!user) return res.writeHead(401).end();
            if (!secure || req.headers.origin !== origin || req.url !== path) return res.writeHead(403).end();
            const accountId = user.actor.accountId;
            res.setHeader('X-Venus-Account-Id', accountId);
            if (domesticLimit(accountId, Date.now())) return res.writeHead(429).end();
            const release = domesticSlots(accountId);
            if (!release) return res.writeHead(429).end();
            try {
                return await relayDomestic(req, res, accountId, domesticSettings(configFolder),
                    () => currentUser(id, origin)?.session === user.session, recordUsage);
            } finally { release(); }
        }
`;
if (!gateway.includes(route)) {
    const anchor="        if (path.startsWith('/oauth2/venus-gpt/')) {";
    gateway=replace(gateway,anchor,route+anchor);
}

let nginx=read(files.nginx);
const location=`location ^~ /oauth2/venus-domestic/v1/ {
    client_max_body_size 16m;
    client_body_buffer_size 16m;
    proxy_read_timeout 130s;
    proxy_buffering off;
    access_log log/nginx/access.log identity_traffic;
    proxy_set_header Content-Type $content_type;
    include identity_proxy.conf;
}

`;
if (!nginx.includes(location))
    nginx=replace(nginx,'location ^~ /oauth2/venus-gpt/ {',location+'location ^~ /oauth2/venus-gpt/ {');

const original=read(files.model);
const raw=original.replace(/^\uFEFF/,'');
const parsed=JSON.parse(raw);
if (parsed.purposes?.venusTranscription?.access!=='device') throw new Error('Transcription must remain on device');
if (parsed.purposes?.venusDomesticChat?.access!=='manager') {
    if (parsed.purposes?.venusDomesticChat?.access!=='device' ||
        parsed.purposes?.venusTranscription?.access!=='device') throw new Error('Unexpected model access policy');
}
let model=original;
if (parsed.purposes.venusDomesticChat.access==='device') {
    const marker=/"venusDomesticChat"\s*:\s*\{/g;
    const match=marker.exec(original);
    if (!match || marker.exec(original)) throw new Error('Missing domestic model policy');
    const next=original.indexOf('"venusTranscription"',match.index);
    if (next<0) throw new Error('Missing transcription policy');
    const section=original.slice(match.index,next);
    const updated=section.replace(/("access"\s*:\s*)"device"/,'$1"manager"');
    if (updated===section) throw new Error('Missing domestic access field');
    model=original.slice(0,match.index)+updated+original.slice(next);
    const checked=JSON.parse(model.replace(/^\uFEFF/,''));
    if (checked.purposes.venusDomesticChat.access!=='manager' || checked.purposes.venusTranscription.access!=='device')
        throw new Error('Invalid updated model policy');
}

const changes=[[files.relay,read(new URL('venus-domestic.ts',import.meta.url))],
    [files.policy,policy],[files.gateway,gateway],[files.nginx,nginx],[files.model,model]];
for (const name of ['venus-account-keys.ts','venus-model-keys.ts']) {
    const file=join(root,'app/nginx/manager',name);
    if (existsSync(file) && !read(file).includes("form.get('catalog') === '2'"))
        changes.push([file,read(new URL(name,import.meta.url))]);
}
for (const [file,value] of changes) {
    if (existsSync(file) && read(file)===value) continue;
    const temp=file+'.'+randomUUID()+'.tmp';
    writeFileSync(temp,value,{flag:'wx',mode:existsSync(file)?statSync(file).mode&0o777:0o600});
    renameSync(temp,file);
    console.log('Updated',file);
}
