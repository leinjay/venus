import {existsSync,readFileSync,writeFileSync,renameSync,statSync} from 'node:fs';
import {join,resolve} from 'node:path';
import {randomUUID} from 'node:crypto';

if (!process.argv[2]) throw Error('Usage: node install-conversation-memory.mjs <venus-remotes directory>');
const root=resolve(process.argv[2]);
const source=new URL('../../config/nginx-manager/',import.meta.url);
const gateway=join(root,'app/nginx/auth/gateway.mjs');
const memory=join(root,'config/nginx-manager/ai_memory.json');
const sync=join(root,'config/nginx-manager/venus-sync.json');
const module=join(root,'app/nginx/manager/venus-sync.ts');
const memoryModule=join(root,'app/nginx/manager/venus-memory.ts');
const conversationModule=join(root,'app/nginx/manager/venus-gpt-conversation.ts');
const server=join(root,'app/nginx/manager/server.ts');
const nginx=join(root,'config/nginx/auth_local.conf');
const mirror=join(root,'code/manager-sync/venus-sync.ts');
const read=file=>readFileSync(file,'utf8');
function replaceOnce(value,before,after) {
    if (value.includes(after)) return value;
    if (value.split(before).length!==2) throw Error('Unexpected Manager gateway version');
    return value.replace(before,after);
}
let text=read(gateway);
if (!text.includes('conversationMigrated')) {
    text=replaceOnce(text,"import { createVenusSync } from '../manager/venus-sync.ts';",
        "import { createVenusSync, migrateConversationRecords } from '../manager/venus-sync.ts';");
    text=replaceOnce(text,'    let venusSync;\n',`    let venusSync, conversationSync, conversationMigrated=false;
    function syncStores() {
        if (!venusSync) venusSync=createVenusSync(join(folder,'venus-sync.sqlite'),gptConversations.memory,
            join(configFolder,'venus-sync.json'));
        if (!conversationSync) conversationSync=createVenusSync(join(folder,'venus-gpt-conversations.sqlite'),
            gptConversations.memory,join(configFolder,'ai_memory.json'),
            (owner,id)=>venusSync.hasTask(owner,id));
        if (!conversationMigrated) {
            migrateConversationRecords(join(folder,'venus-sync.sqlite'),join(folder,'venus-gpt-conversations.sqlite'),
                gptConversations.memory);
            conversationMigrated=true;
        }
    }
`);
    text=replaceOnce(text,`            }, mcpLimit, () => venusSync ??= createVenusSync(join(folder, 'venus-sync.sqlite'), gptConversations.memory,
                join(configFolder, 'venus-sync.json')));`,
        '            }, mcpLimit, () => { syncStores(); return venusSync; });');
    text=replaceOnce(text,`            venusSync ??= createVenusSync(join(folder, 'venus-sync.sqlite'), gptConversations.memory,
                join(configFolder, 'venus-sync.json'));`, '            syncStores();');
    const anchor="            res.setHeader('X-Venus-Account-Id', accountId);\n            if (path === '/oauth2/venus-gpt/memory'";
    text=replaceOnce(text,anchor,`            res.setHeader('X-Venus-Account-Id', accountId);
            if (path === '/oauth2/venus-gpt/conversation-sync' && req.url === path) {
                syncStores();
                return conversationSync.handle(req,res,accountId,
                    () => currentUser(id,origin)?.session === user.session);
            }
            if (path === '/oauth2/venus-gpt/memory'`);
    text=replaceOnce(text,'venusSync?.close(); gptConversations.close();',
        'venusSync?.close(); conversationSync?.close(); gptConversations.close();');
}
const localMemory=JSON.parse(read(memory));
const templateMemory=JSON.parse(read(new URL('ai_memory.json',source)));
localMemory.conversationSync=templateMemory.conversationSync;
for (const scene of ['task','daily','recording','meeting','document']) delete localMemory.scenes[scene].records;
for (const scene of ['task','daily']) localMemory.scenes[scene].archive=templateMemory.scenes[scene].archive;
const changes=[
    [gateway,text],
    [memory,JSON.stringify(localMemory,null,2)+'\n'],
    [sync,read(new URL('venus-sync.json',source))],
    [module,read(new URL('venus-sync.ts',import.meta.url))],
    [memoryModule,read(new URL('venus-memory.ts',import.meta.url))],
    [conversationModule,replaceOnce(read(conversationModule),'    const db = new DatabaseSync(path);',
        "    const db = new DatabaseSync(path);\n    db.exec('PRAGMA secure_delete=ON');")],
    [server,replaceOnce(read(server),
        "loadSyncPolicy(fileURLToPath(new URL('../../../config/nginx-manager/venus-sync.json', import.meta.url)));",
        "loadSyncPolicy(fileURLToPath(new URL('../../../config/nginx-manager/venus-sync.json', import.meta.url)));\nloadSyncPolicy(fileURLToPath(new URL('../../../config/nginx-manager/ai_memory.json', import.meta.url)));")],
    [nginx,read(nginx).includes('location = /oauth2/venus-gpt/conversation-sync {') ? read(nginx) :
        replaceOnce(read(nginx),'location ^~ /oauth2/venus-gpt/ {',`location = /oauth2/venus-gpt/conversation-sync {
    client_max_body_size 2m;
    client_body_buffer_size 2m;
    access_log log/nginx/access.log identity_traffic;
    proxy_set_header Content-Type $content_type;
    include identity_proxy.conf;
}

location ^~ /oauth2/venus-gpt/ {`)],
];
if (existsSync(mirror)) changes.push([mirror,read(new URL('venus-sync.ts',import.meta.url))]);
for (const [file,value] of changes) {
    if (existsSync(file) && read(file)===value) continue;
    const temp=file+'.'+randomUUID()+'.tmp';
    writeFileSync(temp,value,{flag:'wx',mode:existsSync(file)?statSync(file).mode:0o600});
    renameSync(temp,file);
    console.log('Updated',file);
}
