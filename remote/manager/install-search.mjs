// Install Codex-native public search without changing the ordinary conversation worker.
import { existsSync, readFileSync, writeFileSync, renameSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { join, resolve } from 'node:path';

if (!process.argv[2]) throw new Error('Usage: node install-search.mjs <venus-remotes directory>');
const root = resolve(process.argv[2]);
const gateway = join(root, 'app/nginx/auth/gateway.mjs');
const policyFile = join(root, 'app/nginx/manager/ai-policy.ts');
const workerFile = join(root, 'app/nginx/manager/venus-codex.ts');
const configFile = join(root, 'config/nginx-manager/ai_model.json');
const nginxFile = join(root, 'config/nginx/auth_local.conf');
const read = file => readFileSync(file, 'utf8');
function install(file, content) {
    if (existsSync(file) && read(file) === content) return;
    const temp = file + '.' + randomUUID() + '.tmp';
    writeFileSync(temp, content, { flag: 'wx', mode: 0o600 });
    renameSync(temp, file);
}

let source = read(gateway);
function ensureImport(anchor, line) {
    if (source.includes(line)) return;
    if (!source.includes(anchor)) throw new Error('Incompatible gateway imports');
    source = source.replace(anchor, line + '\n' + anchor);
}
source = source.replace("import { enabledPurpose, readPolicy } from '../manager/ai-policy.ts';",
    "import { readPolicy } from '../manager/ai-policy.ts';");
source = source.replace("import { parseAliyunConfig } from '../manager/aliyun-config.ts';\n", '');
ensureImport("import { relayGPT }", "import { readPolicy } from '../manager/ai-policy.ts';");
ensureImport("import { relayGPT }", "import { relayWebSearch } from '../manager/venus-search.ts';");
ensureImport("import { relayWebSearch }", "import { codexSearch } from '../manager/codex-search.ts';");
if (!source.includes('    const webSearchLimit = createRateLimiter(12);'))
    source = source.replace('    const gptLimit =', '    const webSearchLimit = createRateLimiter(12);\n    const gptLimit =');
const gptRoute = "        if (path.startsWith('/oauth2/venus-gpt/')) {";
const oldRoute = "        if (path === '/oauth2/venus-search/v1'";
const route = `        if (path === '/oauth2/venus-search/v1' || path === '/oauth2/venus-gpt/v1/web-search') {
            const user = currentUser(id, origin);
            if (!user) return res.writeHead(401).end();
            if (!secure || req.headers.origin !== origin || req.url !== path) return res.writeHead(403).end();
            const accountId = user.actor.accountId;
            res.setHeader('X-Venus-Account-Id', accountId);
            if (webSearchLimit(accountId, Date.now())) return res.writeHead(429).end();
            if (path === '/oauth2/venus-gpt/v1/web-search' && gptLimit(accountId, Date.now()))
                return res.writeHead(429).end();
            return relayWebSearch(req, res, accountId, () => currentUser(id, origin)?.session === user.session,
                () => codexSearch(readPolicy(configFolder), configFolder));
        }
`;
const start = source.indexOf(oldRoute), end = source.indexOf(gptRoute, start < 0 ? 0 : start);
if (end < 0) throw new Error('Missing GPT route');
source = start >= 0 ? source.slice(0, start) + route + source.slice(end) :
    source.slice(0, end) + route + source.slice(end);

let policy = read(policyFile);
const oldValidation = `        check(search.source==='aliyun' && search.access==='manager' && typeof search.enabled==='boolean' &&
            s.aliyun.chatModels.includes(search.model) &&
            ['none','low','medium','high'].includes(search.effort), 'venusWebSearch');`;
const newValidation = `        check(search.source==='codex' && search.access==='manager' && typeof search.enabled==='boolean' &&
            s.codex.models.includes(search.model) && !/astra/i.test(search.model) &&
            (s.codex.efforts??efforts).includes(search.effort), 'venusWebSearch');`;
if (!policy.includes(newValidation)) {
    if (!policy.includes(oldValidation)) throw new Error('Incompatible search policy');
    policy = policy.replace(oldValidation, newValidation);
}
const config = JSON.parse(read(configFile));
const search = config?.purposes?.venusWebSearch;
if (!search || !config.sources?.codex?.models?.includes('gpt-6.2-sol'))
    throw new Error('Missing Codex search model');
if (search.source === 'aliyun') {
    Object.assign(search, { desc:'由 Codex 原生实时搜索为国内模型和 GPT 检索公开关键词，仅返回实际搜索的资料和来源。',
        source:'codex', model:'gpt-6.2-sol', effort:'low' });
} else if (search.source !== 'codex') throw new Error('Unsupported search source');
delete config.purposes.venusGPTChat.searchEffort;

// identity_proxy.conf forwards only explicitly allowed headers. Keep SSE negotiation
// and the longer search timeout local to the two public search endpoints.
let nginx = read(nginxFile);
const anchor = 'location ^~ /oauth2/ {';
if (nginx.split(anchor).length !== 2) throw new Error('Incompatible Nginx gateway');
for (const path of ['/oauth2/venus-search/v1', '/oauth2/venus-gpt/v1/web-search']) {
    const location = `location = ${path} {`;
    const block = `${location}
    client_max_body_size 1k;
    client_body_buffer_size 1k;
    proxy_read_timeout 75s;
    proxy_buffering off;
    access_log log/nginx/access.log identity_traffic;
    proxy_set_header Content-Type $content_type;
    proxy_set_header Accept $http_accept;
    include identity_proxy.conf;
}

`;
    if (nginx.includes(block)) continue;
    if (nginx.includes(location)) throw new Error('Conflicting search location: ' + path);
    nginx = nginx.replace(anchor, block + anchor);
}

install(join(root, 'app/nginx/manager/codex-search.ts'), read(new URL('./codex-search.ts', import.meta.url)));
install(join(root, 'app/nginx/manager/venus-search.ts'), read(new URL('./venus-search.ts', import.meta.url)));
if (!read(workerFile).includes('isolatedDynamicTools:true')) throw new Error('Incompatible Codex worker');
install(workerFile, read(new URL('./venus-codex.ts', import.meta.url)));
install(policyFile, policy);
install(gateway, source);
install(configFile, JSON.stringify(config, null, 2) + '\n');
install(nginxFile, nginx);
