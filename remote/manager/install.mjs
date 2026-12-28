import { existsSync, readFileSync, writeFileSync, renameSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { directAssistantChanges } from './direct-assistant.mjs';
import { randomUUID } from 'node:crypto';

if (!process.argv[2]) throw new Error('Usage: node install.mjs <venus-remotes directory> [--direct-only]');
if (process.argv[3] && process.argv[3] !== '--direct-only') throw new Error('Unknown install mode');
const directOnly = process.argv[3] === '--direct-only';
const root = resolve(process.argv[2]);
const gateway = join(root, 'app/nginx/auth/gateway.mjs');
const config = join(root, 'config/nginx/auth_local.conf');
const modulePath = join(root, 'app/nginx/manager/venus-sync.ts');
const policyPath = join(root, 'config/nginx-manager/venus-sync.json');
const accountPath = join(root, 'app/nginx/manager/venus-account-keys.ts');
const keysPath = join(root, 'app/nginx/manager/venus-model-keys.ts');
const gptPath = join(root, 'app/nginx/manager/venus-gpt.ts');
const read = path => readFileSync(path, 'utf8');
function inject(text, before, insertion) {
    if (text.includes(insertion)) return text;
    if (text.split(before).length !== 2) throw new Error('Unexpected server version. Check ' + before);
    return text.replace(before, insertion + before);
}

let source = read(gateway);
const changes = [[accountPath, read(new URL('venus-account-keys.ts', import.meta.url))]];
if (!directOnly) {
source = inject(source, "import { createHash }", "import { createVenusSync } from '../manager/venus-sync.ts';\n");
source = inject(source, "import { createHash }", "import { modelKeyEnvelope } from '../manager/venus-model-keys.ts';\n");
source = inject(source, "import { createHash }", `import { relayGPT } from '../manager/venus-gpt.ts';
import { settingsFrom } from '../manager/assistant-openai.ts';
import { recordUsage } from '../manager/usage-meter.ts';
import { createRateLimiter } from '../../../code/shared/rate-limit.ts';
`);
source = inject(source, "    const sessions = accounts.openSessions();", "    const gptLimit = createRateLimiter(120);\n");
source = inject(source, "        if (path === '/oauth2/reset') return", `        if (path.startsWith('/oauth2/venus-gpt/')) {
            const user = currentUser(id, origin);
            if (!user) return res.writeHead(401).end();
            if (!secure || req.headers.origin !== origin) return res.writeHead(403).end();
            const accountId = user.actor.accountId;
            res.setHeader('X-Venus-Account-Id', accountId);
            if (gptLimit(accountId, Date.now())) return res.writeHead(429).end();
            const settings = await settingsFrom(join(configFolder, 'openai.json'));
            return relayGPT(req, res, accountId, settings, () => currentUser(id, origin)?.session === user.session, recordUsage);
        }
`);
source = inject(source, "        const create = path === '/oauth2/account/users'", `        if (path === '/oauth2/account/model-keys') {
            if (req.method !== 'POST') return res.writeHead(405, { Allow: 'POST' }).end();
            if (!secure || req.headers.origin !== origin) return res.writeHead(403).end();
            const fields = await readForm(req);
            if (!fields) return res.writeHead(400).end();
            const settings = await settingsFrom(join(configFolder, 'openai.json'));
            if (currentUser(id, origin)?.session !== session) return res.writeHead(401).end();
            const models = settings.apiKey ? settings.models.map(model => model.id) : [];
            const result = modelKeyEnvelope(configFolder, actor.accountId, session.csrf, fields, models);
            return json(res, result.status, result.body);
        }
`);
source = inject(source, '    async function route(req, res)', '    let venusSync;\n');
source = inject(source, "        if (path === '/oauth2/reset') return",
    "        if (path === '/oauth2/venus-sync/v1') {\n" +
    "            const user = currentUser(id, origin);\n" +
    "            if (!user) return res.writeHead(401).end();\n" +
    "            if (req.headers.origin !== origin || req.url !== path) return res.writeHead(403).end();\n" +
    "            res.setHeader('X-Venus-Account-Id', user.actor.accountId);\n" +
    "            venusSync ??= createVenusSync(join(folder, 'venus-sync.sqlite'), undefined, join(configFolder, 'venus-sync.json'));\n" +
    "            return venusSync.handle(req, res, user.actor.accountId, () => currentUser(id, origin)?.session === user.session);\n" +
    "        }\n");
source = inject(source, 'notices.close(); monitor.close(); accounts.close();', 'venusSync?.close(); ');
let nginx = inject(read(config), 'location ^~ /oauth2/ {',
    'location = /oauth2/venus-sync/v1 {\n' +
    '    client_max_body_size 2m;\n    client_body_buffer_size 2m;\n' +
    '    access_log log/nginx/access.log identity_traffic;\n' +
    '    proxy_set_header Content-Type $content_type;\n    include identity_proxy.conf;\n}\n\n');
nginx = inject(nginx, 'location ^~ /oauth2/ {', `location ^~ /oauth2/venus-gpt/ {
    client_max_body_size 16m;
    client_body_buffer_size 16m;
    proxy_read_timeout 130s;
    proxy_buffering off;
    access_log log/nginx/access.log identity_traffic;
    proxy_set_header Content-Type $content_type;
    include identity_proxy.conf;
}

`);
changes.push([policyPath, read(new URL('../../config/nginx-manager/venus-sync.json', import.meta.url))],
    [modulePath, read(new URL('venus-sync.ts', import.meta.url))],
    [gptPath, read(new URL('venus-gpt.ts', import.meta.url))],
    [keysPath, read(new URL('venus-model-keys.ts', import.meta.url))], [config, nginx]);
}

if (!source.includes("import { atlasKeyEnvelope, aliyunKeyEnvelope }")) {
    source = inject(source, "import { createHash }", "import { atlasKeyEnvelope, aliyunKeyEnvelope } from '../manager/venus-account-keys.ts';\n");
}
if (!source.includes("path === '/oauth2/account/atlas-key'")) {
    source = inject(source, "        if (path === '/oauth2/account/model-keys') {", `        if (path === '/oauth2/account/atlas-key' || path === '/oauth2/account/aliyun-key') {
            if (req.method !== 'POST') return res.writeHead(405, { Allow: 'POST' }).end();
            if (!secure || req.headers.origin !== origin) return res.writeHead(403).end();
            const fields = await readForm(req);
            if (!fields) return res.writeHead(400).end();
            if (currentUser(id, origin)?.session !== session) return res.writeHead(401).end();
            const envelope = path === '/oauth2/account/atlas-key' ? atlasKeyEnvelope : aliyunKeyEnvelope;
            const result = envelope(configFolder, actor.accountId, session.csrf, fields);
            return json(res, result.status, result.body);
        }
`);
}
changes.push(...directAssistantChanges(join(root, 'app/nginx/manager')), [gateway, source]);
for (const [file, next] of changes) {
    if (existsSync(file) && read(file) === next) continue;
    const temp = file + '.' + randomUUID() + '.tmp';
    writeFileSync(temp, next, { flag: 'wx', mode: file === policyPath ? 0o600 : 0o666 });
    renameSync(temp, file);
    console.log('Updated', file);
}
