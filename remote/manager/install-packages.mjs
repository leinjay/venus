import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync, renameSync, mkdtempSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { resolve, join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(process.argv[2] ?? '.');
const source = dirname(fileURLToPath(import.meta.url));
const read = file => readFileSync(file, 'utf8');
const gateway = join(root, 'app/nginx/auth/gateway.mjs');
const browser = join(root, 'app/nginx/manager/browser/account.ts');
const page = join(root, 'app/nginx/html/account.html');
const compiled = join(root, 'app/nginx/html/account.js');
const modulePath = join(root, 'app/nginx/manager/venus-install.mjs');
const backup = mkdtempSync(join(root, 'cache/macos/backups/venus-install-'));
const output = join(backup, 'compiled');
const originals = [gateway, browser, page, compiled, modulePath];
for (const file of originals) if (existsSync(file)) copyFileSync(file, join(backup, file.split('/').pop()));
function inject(text, anchor, block) {
    if (text.includes(block)) return text;
    if (text.split(anchor).length !== 2) throw Error('Account integration point missing or ambiguous.');
    return text.replace(anchor, () => block + anchor);
}
function replace(file, text) {
    const temporary = file + '.new';
    writeFileSync(temporary, text, {mode: 0o600});
    renameSync(temporary, file);
}
let server = read(gateway);
server = inject(server, "import { pairingRoute }", "import { openInstalls, InstallError } from '../manager/venus-install.mjs';\n");
server = inject(server, '    async function accountRequest(', '    let installs;\n');
server = inject(server, "        if (path === '/oauth2/account/avatar')", `        if (path === '/oauth2/account/installs') {
            if (req.method !== 'GET' && req.method !== 'POST') return res.writeHead(405).end();
            if (req.method === 'POST' && req.headers.origin !== origin) return res.writeHead(403).end();
            const form = req.method === 'POST' ? await readForm(req) : null;
            if (currentUser(id, origin)?.session !== session) return res.writeHead(401).end();
            if (req.method === 'POST' && (!form || form.get('csrf') !== session.csrf ||
                new Set(form.keys()).size !== form.size)) return res.writeHead(403).end();
            installs ??= openInstalls(join(folder, 'venus-install'));
            try {
                if (!form) return json(res, 200, installs.list(actor));
                return json(res, 200, installs.command(actor, form,
                    target => accounts.directory().some(account => account.accountId === target && account.enabled)));
            } catch (error) {
                if (error instanceof InstallError) return json(res, error.status, { message: error.message });
                throw error;
            }
        }
`);
server = inject(server, 'venusSync?.close();', 'installs?.close(); ');
let client = read(browser);
client = inject(client, 'function renderDirectory() {', read(join(source, 'installation-account.ts')) + '\n');
client = inject(client, '        ops.append(monitor);', `        if (user.enabled) {
            const install = item('button', '发起安装', 'plain');
            install.onclick = () => requestInstall(user);
            ops.append(install);
        }
`);
client = inject(client, "        input('search').oninput = renderDirectory;", `        button('install-build').onclick = () => {
            if (confirm('在安装主机编译当前代码并发布新版本？')) void loadInstalls(new URLSearchParams({ action: 'build' }));
        };
        button('install-refresh').onclick = () => loadInstalls();
        void loadInstalls();
`);
const html = inject(read(page), '      <section id="sender"', `      <section id="installations" class="card applications" aria-labelledby="install-title">
        <div class="review-heading"><h2 id="install-title">Venus 安装包</h2>
          <button id="install-refresh" class="plain" type="button">刷新</button>
        </div>
        <div class="row">
          <select id="install-package" aria-label="选择安装包" disabled></select>
          <button id="install-build" type="button">编译当前代码</button>
        </div>
        <p id="install-message" role="status"></p>
        <div id="install-requests"></div>
      </section>
`);
try {
    mkdirSync(output);
    replace(browser, client);
    execFileSync(process.execPath, [join(root, 'node_modules/typescript/bin/tsc'), '-p',
        join(root, 'app/nginx/manager/tsconfig.browser.json'), '--outDir', output], {cwd: root, stdio: 'inherit'});
    replace(modulePath, read(join(source, 'venus-install.mjs')));
    replace(gateway, server);
    execFileSync(process.execPath, ['--check', gateway]);
    replace(compiled, read(join(output, 'account.js')));
    replace(page, html);
    console.log('Venus 安装服务已写入。备份目录 ' + backup);
} catch (error) {
    for (const file of originals) {
        const saved = join(backup, file.split('/').pop());
        if (existsSync(saved)) copyFileSync(saved, file);
        else rmSync(file, {force: true});
    }
    throw error;
}
