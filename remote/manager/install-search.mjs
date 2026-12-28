// Targeted extension for the macOS Manager. Preserve existing memory, MCP and sync routes.
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync, renameSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { join, resolve } from 'node:path';

if (!process.argv[2]) throw new Error('Usage: node install-search.mjs <venus-remotes directory>');
const root = resolve(process.argv[2], 'app/nginx');
const gateway = join(root, 'auth/gateway.mjs');
const worker = join(root, 'manager/venus-codex.ts');
const tool = join(root, 'manager/codex-search.ts');
const search = join(root, 'manager/venus-search.ts');
const read = file => readFileSync(file, 'utf8');
const original = read(gateway);
let source = original;
function insert(anchor, value) {
    if (source.includes(value)) return;
    if (source.split(anchor).length !== 2) throw new Error('Incompatible gateway version');
    source = source.replace(anchor, value + anchor);
}
for (const file of ['ai-policy.ts', 'aliyun-config.ts', 'usage-meter.ts']) {
    if (!existsSync(join(root, 'manager', file))) throw new Error('Missing ' + file);
}
insert("import { relayGPT }", "import { relayWebSearch } from '../manager/venus-search.ts';\n" +
    "import { enabledPurpose, readPolicy } from '../manager/ai-policy.ts';\n" +
    "import { parseAliyunConfig } from '../manager/aliyun-config.ts';\n");
insert("import { relayWebSearch }", "import { codexSearch } from '../manager/codex-search.ts';\n");
insert('    const gptLimit =', '    const webSearchLimit = createRateLimiter(12);\n');
const oldRoute = "        if (path === '/oauth2/venus-search/v1') {";
const gptRoute = "        if (path.startsWith('/oauth2/venus-gpt/')) {";
const codexSetup = `            let codex;
            if (path === '/oauth2/venus-gpt/v1/web-search') {
                if (gptLimit(accountId, Date.now())) return res.writeHead(429).end();
                codex = codexSearch(await mobileSettings(configFolder), gptConversations);
                if (!codex) return res.writeHead(503).end();
            }
`;
const route = `        if (path === '/oauth2/venus-search/v1' || path === '/oauth2/venus-gpt/v1/web-search') {
            const user = currentUser(id, origin);
            if (!user) return res.writeHead(401).end();
            if (!secure || req.headers.origin !== origin || req.url !== path) return res.writeHead(403).end();
            const accountId = user.actor.accountId;
            res.setHeader('X-Venus-Account-Id', accountId);
            if (webSearchLimit(accountId, Date.now())) return res.writeHead(429).end();
${codexSetup}            return relayWebSearch(req, res, accountId, () => currentUser(id, origin)?.session === user.session, () => {
                const policy = readPolicy(configFolder);
                if (!enabledPurpose(policy, 'venusDomesticChat')) return;
                const models = policy.purposes.venusDomesticChat.models ?? policy.sources.aliyun.chatModels;
                try {
                    const { apiKey } = parseAliyunConfig(readFileSync(join(configFolder, 'alicloud.json'), 'utf8'));
                    return { apiKey, models };
                } catch { return; }
            }, recordUsage, fetch, codex);
        }
`;
if (source.includes(oldRoute)) {
    const previous = route.replace(route.split('\n')[0], oldRoute)
        .replace(codexSetup, '').replace('recordUsage, fetch, codex);', 'recordUsage);');
    if (!source.includes(previous)) throw new Error('Unexpected search route');
    source = source.replace(previous, route);
} else {
    insert(gptRoute, route);
}
const originalWorker = read(worker);
const patched = originalWorker.includes("from './codex-search.ts'") ? originalWorker :
    execFileSync('/usr/bin/patch', ['-s', '-f', '-F', '0', '-o', '-', '-r', '/dev/null', worker], {
        input: read(new URL('./codex-search.patch', import.meta.url)), encoding: 'utf8',
    });
if (!patched.includes('isolatedDynamicTools:true,dynamicTools:lookup ? [publicSearchTool] : []') ||
    !patched.includes("web_search:'disabled'")) throw new Error('Incompatible isolated worker');
for (const [file, next] of [[tool, read(new URL('./codex-search.ts', import.meta.url))],
    [search, read(new URL('./venus-search.ts', import.meta.url))], [worker, patched], [gateway, source]]) {
    if (existsSync(file) && read(file) === next) continue;
    if (file === worker && read(file) !== originalWorker) throw new Error('Worker changed during installation');
    if (file === gateway && read(file) !== original) throw new Error('Gateway changed during installation');
    const temp = file + '.' + randomUUID() + '.tmp';
    writeFileSync(temp, next, { flag: 'wx', mode: 0o600 });
    renameSync(temp, file);
}
