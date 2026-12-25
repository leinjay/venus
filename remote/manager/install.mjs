import { existsSync, readFileSync, writeFileSync, renameSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';

if (!process.argv[2]) throw new Error('Usage: node install.mjs <venus-remotes directory>');
const root = resolve(process.argv[2]);
const gateway = join(root, 'app/nginx/auth/gateway.mjs');
const config = join(root, 'config/nginx/auth_local.conf');
const modulePath = join(root, 'app/nginx/manager/venus-sync.ts');
const read = path => readFileSync(path, 'utf8');
function inject(text, before, insertion) {
    if (text.includes(insertion)) return text;
    if (text.split(before).length !== 2) throw new Error('Unexpected server version. Check ' + before);
    return text.replace(before, insertion + before);
}

let source = inject(read(gateway), "import { createHash }", "import { createVenusSync } from '../manager/venus-sync.ts';\n");
source = inject(source, '    async function route(req, res)', '    let venusSync;\n');
source = inject(source, "        if (path === '/oauth2/reset') return",
    "        if (path === '/oauth2/venus-sync/v1') {\n" +
    "            const user = currentUser(id, origin);\n" +
    "            if (!user) return res.writeHead(401).end();\n" +
    "            if (req.headers.origin !== origin || req.url !== path) return res.writeHead(403).end();\n" +
    "            res.setHeader('X-Venus-Account-Id', user.actor.accountId);\n" +
    "            venusSync ??= createVenusSync(join(folder, 'venus-sync.sqlite'));\n" +
    "            return venusSync.handle(req, res, user.actor.accountId, () => currentUser(id, origin)?.session === user.session);\n" +
    "        }\n");
source = inject(source, 'notices.close(); monitor.close(); accounts.close();', 'venusSync?.close(); ');
const nginx = inject(read(config), 'location ^~ /oauth2/ {',
    'location = /oauth2/venus-sync/v1 {\n' +
    '    client_max_body_size 2m;\n    client_body_buffer_size 2m;\n' +
    '    access_log log/nginx/access.log identity_traffic;\n' +
    '    proxy_set_header Content-Type $content_type;\n    include identity_proxy.conf;\n}\n\n');
for (const [file, next] of [[modulePath, read(new URL('venus-sync.ts', import.meta.url))], [gateway, source], [config, nginx]]) {
    if (existsSync(file) && read(file) === next) continue;
    const temp = file + '.' + randomUUID() + '.tmp';
    writeFileSync(temp, next, { flag: 'wx' });
    renameSync(temp, file);
    console.log('Updated', file);
}
