// Apply to the separately deployed Venus Remotes tree, keeping local changes outside the hunks.
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';

if (!process.argv[2]) throw Error('Usage: node remote/perspective/install.mjs <venus-remotes directory>');
const root = resolve(process.argv[2]);
const cwd = join(root, 'app/venus_perspective');
const read = file => readFileSync(file, 'utf8').replaceAll('\r\n','\n');
const patch = read(new URL('./reader.patch', import.meta.url));
const args = ['apply','--ignore-space-change','--whitespace=nowarn'];
const options = {cwd, input:patch};
const check = (...flags) => spawnSync('git',[...args,'--check',...flags],options).status === 0;
const applied = check('--reverse');
if (!applied && !check()) throw Error('Perspective source differs. Review reader.patch against the installed version.');
if (!applied) execFileSync('git',args,options);
if (!read(join(cwd,'src/book-voice.ts')).includes("from './aliyun-tts.ts'")) throw Error('Patch did not apply');

for (const name of ['src/aliyun-tts.ts','scripts/aliyun-voices.json','test/aliyun-tts.test.mjs']) {
    const target = join(cwd,name);
    const source = name.split('/').at(-1) + (name.startsWith('test/') ? '.in' : '');
    const contents = read(new URL('./' + source, import.meta.url));
    if (existsSync(target) && read(target) === contents) continue;
    const temporary = target + '.' + randomUUID() + '.tmp';
    writeFileSync(temporary,contents,{flag:'wx'});
    renameSync(temporary,target);
    console.log('Updated',name);
}

const tsc = join(root,'node_modules/typescript/bin/tsc');
execFileSync(process.execPath,[tsc,'-p','tsconfig.browser.json'],{cwd,stdio:'inherit'});
console.log('Perspective reader built. Restart Perspective to reload the server and voice catalogue.');
