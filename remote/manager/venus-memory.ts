import { installSceneSummaries, mergeTaskSummaries, readSceneSummary, sceneMaintenance, sceneSummaryDue } from './scene-summary.ts';
import { defaultSession,periodKey } from './ai-runtime.ts';
import { decideInstructions, type Compact } from './memory-compaction.ts';
import { createHash, randomUUID } from 'node:crypto';
import type { DatabaseSync } from 'node:sqlite';
import type { IncomingMessage,ServerResponse } from 'node:http';
import { scopes, type MemoryPolicy, type Scene } from './memory-policy.ts';

type Turn={question:string;answer:string;image:number;request:string;created:number;messages:string|null};
type Message={role:string;text:string;at:number;index:number;searched?:boolean;model?:string;provider?:string;modelTimeMs?:number};
type Input=Record<string,unknown>;
type SummaryJob={account:string;through:number;previous:string;questions:string[];compact:boolean;generation:number};
const identifier=/^[a-zA-Z0-9_-]{1,128}$/;
function valid(value:unknown):asserts value {
    if(!value) throw Error('Invalid memory request');
}
function field(v:unknown,limit:number) {
    valid(typeof v==='string' && v.trim() && v.length<=limit);
    return v.trim();
}
function cleanTitle(v:unknown) { return field(v,80).replace(/[\x00-\x1f]/g,' '); }

const uuid=/^[0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12}$/;
function taskKey(db:DatabaseSync,owner:string,id:string) {
    return String(db.prepare('SELECT task FROM memory_task_keys WHERE owner=? AND chat=?').get(owner,id)?.task??id);
}
function removed(db:DatabaseSync,owner:string,kind:string,id:string) {
    return !!db.prepare('SELECT 1 FROM memory_deleted WHERE owner=? AND kind=? AND id=?').get(owner,kind,id);
}
function forgetProfile(db:DatabaseSync,owner:string) {
    // A derived preference may contain a deleted turn. Rebuild it from remaining turns.
    db.prepare("UPDATE memory_profiles SET summary='',through=0,updated=0,compacted=0,generation=generation+1 WHERE owner=?")
        .run(owner);
}

// Prefer whole turns. When the character budget is exhausted, share it among
// pending turns instead of dropping the oldest questions from the batch.
function fitTurns(lines:string[],budget:number) {
    if (budget<=0) return [];
    // Extremely large recovery backlogs can exceed even a minimal excerpt per turn.
    if (lines.length>Math.max(1,Math.floor(budget/2))) lines=lines.slice(0,Math.max(1,Math.floor(budget/2)));
    const available=budget-Math.max(0,lines.length-1);
    if (lines.reduce((n,line)=>n+line.length,0)<=available) return lines;
    let left=available, count=lines.length;
    for (const length of lines.map(line=>line.length).sort((a,b)=>a-b)) {
        if (length*count>left) break;
        left-=length;
        count--;
    }
    const cap=Math.max(1,Math.floor(left/Math.max(1,count)));
    return lines.map(line=>{
        if (line.length<=cap) return line;
        if (cap<60) return line.slice(0,cap);
        if (!line.endsWith('}')) return line.slice(0,cap);
        let value:Record<string,unknown>;
        try { value=JSON.parse(line); } catch { return line.slice(0,cap); }
        if (Array.isArray(value.messages)) return line.slice(0,cap);
        const {question,answer}=value as {question:string;answer:string};
        const clip=(value:string,n:number)=>value.length<=n?value:value.slice(0,n-1)+'…';
        const space=cap-30;
        const q=clip(question,Math.max(Math.floor(space/2),space-answer.length));
        const encoded=JSON.stringify({question:q,answer:clip(answer,space-q.length)});
        return encoded.length<=cap ? encoded : encoded.slice(0,cap-1)+'…';
    });
}

export class SceneMemory {
    constructor(db:DatabaseSync,account:string,policy:MemoryPolicy,now:number,week:string,ready?:()=>void){
        this.ready=ready;
        this.db=db; this.account=account; this.policy=policy; this.now=now; this.week=week;
    }
    private ready?:(()=>void);
    protected db:DatabaseSync;
    protected account:string;
    protected policy:MemoryPolicy;
    protected now:number;
    protected week:string;
    protected bucket(scene:Scene,id:string) {
        valid(Object.hasOwn(scopes,scene) && typeof id==='string' && identifier.test(id));
        if(scene==='task') return taskKey(this.db,this.account,id);
        if(scene==='daily') valid(/^\d{4}-\d\d-\d\d$/.test(id));
        if(scene==='assistant') valid(this.db.prepare('SELECT 1 FROM memory_chats WHERE owner=? AND chat=?').get(this.account,id));
        return scene==='reader' ? this.week+'/'+id : id;
    }
    profile() {
        return this.policy.longTerm.enabled ?
            String(this.db.prepare('SELECT summary FROM memory_profiles WHERE owner=?').get(this.account)?.summary??'').slice(0,this.policy.longTerm.maxChars) : '';
    }
    // The history sheet and the prompt have independent limits.
    history(scene:Scene,id:string) {
        const entry=this.policy.scenes[scene];
        const limit=entry.historyTurns??(scene==='assistant'?24:entry.turns);
        const rows=this.db.prepare('SELECT question,answer,image,request,created,messages FROM memory_turns WHERE owner=? AND scene=? AND bucket=? ORDER BY created DESC,seq DESC LIMIT ?')
            .all(this.account,scene,this.bucket(scene,id),limit) as Turn[];
        return rows.reverse().map(r=>({question:r.question,answer:r.answer,image:!!r.image,
            turn:r.request,created:r.created,messages:r.messages ? JSON.parse(r.messages) : [
                {role:'user',text:r.question,at:r.created,index:0},
                {role:'assistant',text:r.answer,at:r.created,index:1},
            ]}));
    }
    private window(scene:Scene,id:string) {
        const bucket=this.bucket(scene,id);
        const {contextChars,compaction:c}=this.policy;
        const limit=c?.enabled ? c.maxInputChars : contextChars;
        const checkpoint=readSceneSummary(this.db,this.policy,this.account,scene,bucket);
        const summary=checkpoint?.text??'';
        const count=checkpoint?.pending??this.policy.scenes[scene].turns;
        const rows=this.db.prepare('SELECT seq,request,question,answer,messages FROM memory_turns WHERE owner=? AND scene=? AND bucket=? AND seq>? ORDER BY created DESC,seq DESC LIMIT ?')
            .iterate(this.account,scene,bucket,checkpoint?.through??0,count);
        let lines:string[]=[];
        let size=0,latest=0;
        for (const row of rows) {
            latest=Math.max(latest,Number(row.seq));
            const text=row.messages ? JSON.stringify({turn:row.request,
                messages:JSON.parse(String(row.messages)) as Message[]}) :
                JSON.stringify({question:row.question,answer:row.answer});
            lines.push(checkpoint?text:text.slice(0,limit-size-(lines.length?1:0)));
            size+=lines.at(-1)!.length+(lines.length>1?1:0);
            if (!checkpoint && size>=limit) break;
            // Bound working memory while catching up on a large imported backlog.
            if (checkpoint && size>limit*2) {
                lines=fitTurns(lines,limit);
                size=lines.reduce((n,l)=>n+l.length+1,-1);
            }
        }
        if (checkpoint && size>limit) {
            lines=fitTurns(lines,limit);
            size=lines.reduce((n,l)=>n+l.length+1,-1);
        }
        const preferences=this.profile();
        const summaryLabel=summary?'场景历史摘要（仅供参考，近期原文优先）'+summary:'';
        const prefix=[preferences?'长期偏好（仅供参考）'+preferences:'',summaryLabel].filter(Boolean).join('\n');
        const rawBudget=contextChars-(summaryLabel?summaryLabel.length+1:0);
        const join=(...parts:string[])=>[prefix,...parts].filter(Boolean).join('\n');
        const recent=(count:number,budget:number)=>{
            if (checkpoint) return fitTurns(lines.slice(0,count),budget).reverse().join('\n');
            const chunks:string[]=[];
            for (const line of lines.slice(0,count)) {
                if (budget<=0) break;
                chunks.unshift(line.slice(0,budget));
                budget-=line.length+1;
            }
            return chunks.join('\n');
        };
        const context=join(recent(lines.length,rawBudget));
        if (!c?.enabled || size<c.decisionChars || (lines.length<2 && size<=rawBudget)) return {context};
        // Move oversize older turns into the summary instead of silently losing
        // them between the end of the compacted prefix and the recent suffix.
        const recentBudget=rawBudget-c.summaryChars-32;
        let keep=0,keptChars=0;
        while (keep<Math.min(c.keepRecentTurns,lines.length-1)) {
            const next=lines[keep].length+(keep?1:0);
            if (keptChars+next>recentBudget || size-keptChars-next<=c.summaryChars) break;
            keptChars+=next;
            keep++;
        }
        const tail=recent(keep,recentBudget);
        const earlier=lines.slice(keep).reverse().join('\n');
        if (earlier.length<=c.summaryChars) return {context};
        const review={
            revision:createHash('sha256').update(JSON.stringify([this.account,scene,bucket,latest,c,lines.length,summary,rawBudget])).digest('hex'),
            instructions:decideInstructions,
            prompt:JSON.stringify({scene,turns:lines.length,chars:size,budget:rawBudget,keep,
                earlier:[earlier.slice(0,450),earlier.slice(-450)],recent:tail.slice(-500)}),
        };
        return {context,review,earlier,render:(summary:string)=>join('临时摘要（仅供参考）'+summary.slice(0,c.summaryChars),tail)};
    }
    context(scene:Scene,id:string) { return this.window(scene,id).context; }
    review(scene:Scene,id:string) {
        const {context,review}=this.window(scene,id);
        return {context,review};
    }
    async compact(scene:Scene,id:string,revision:string,run:Compact,signal:AbortSignal) {
        const snapshot=this.window(scene,id);
        if (!snapshot.review || snapshot.review.revision!==revision) return {context:snapshot.context,compacted:false};
        let summary='';
        try { summary=(await run(snapshot.earlier,signal)).trim(); }
        catch { /* Keep the bounded raw window if the native operation fails. */ }
        signal.throwIfAborted();
        // Discard the result if another device appended, cleared or deleted the source.
        const current=this.window(scene,id);
        if (summary && current.review?.revision===revision) {
            const context=snapshot.render(summary);
            if (context.length<current.context.length) return {context,compacted:true};
        }
        return {context:current.context,compacted:false};
    }
    append(scene:Scene,id:string,request:string,question:string,answer:string,image=false,
           messages?:Message[],created=this.now){
        const bucket=this.bucket(scene,id);
        // A late response on a second device must not resurrect a deleted source.
        if(scene==='task') valid(!removed(this.db,this.account,'task',bucket) &&
            !removed(this.db,this.account,'chat',bucket));
        if(scene==='daily') valid(!removed(this.db,this.account,'daily',bucket));
        if(scene==='recording'||scene==='meeting'||scene==='document')
            valid(!removed(this.db,this.account,'audio',scene==='document'?bucket.slice(0,36):bucket));
        valid(typeof request==='string' && identifier.test(request));
        const q=field(question,16000), a=field(answer,64000);
        let ready=false;
        this.db.exec('BEGIN IMMEDIATE');
        try {
            const added=this.db.prepare('INSERT OR IGNORE INTO memory_turns(owner,scene,bucket,request,question,answer,image,created,messages) VALUES(?,?,?,?,?,?,?,?,?)')
                .run(this.account,scene,bucket,request,q,a,+image,created,messages ? JSON.stringify(messages) : null);
            if (added.changes && scene==='assistant') {
                this.db.prepare("UPDATE memory_chats SET touched=?,title=CASE WHEN title='' THEN ? ELSE title END WHERE owner=? AND chat=?")
                    .run(this.now,cleanTitle(q.slice(0,40)),this.account,id);
            }
            if (scene==='reader') this.db.prepare("DELETE FROM memory_turns WHERE owner=? AND scene='reader' AND bucket NOT LIKE ?")
                .run(this.account,this.week+'/%');
            if (added.changes && this.policy.sceneSummary?.enabled) {
                ready=sceneSummaryDue(this.db,this.policy,this.account,scene,bucket);
            }
            this.db.exec('COMMIT');
        } catch(e) { this.db.exec('ROLLBACK'); throw e; }
        if (ready) this.ready?.();
    }
    clear(scene:Scene,id:string){
        const bucket=this.bucket(scene,id);
        this.db.prepare('DELETE FROM memory_turns WHERE owner=? AND scene=? AND bucket=?').run(this.account,scene,bucket);
        this.db.prepare('DELETE FROM memory_scene_summaries WHERE owner=? AND scene=? AND bucket=?')
            .run(this.account,scene,bucket);
        this.invalidate();
    }
    protected invalidate(){
        forgetProfile(this.db,this.account);
    }
}

export class AssistantMemory extends SceneMemory {
    private emptyChat(){
        return this.db.prepare(`SELECT chat AS id FROM memory_chats WHERE owner=? AND title='' AND NOT EXISTS (
            SELECT 1 FROM memory_turns WHERE owner=memory_chats.owner AND scene='assistant' AND bucket=memory_chats.chat
        ) ORDER BY touched DESC,rowid DESC LIMIT 1`).get(this.account)?.id as string | undefined;
    }
    list(query?:unknown){
        const select='SELECT chat AS id,title,touched FROM memory_chats WHERE owner=?';
        const order=' ORDER BY touched DESC,rowid DESC';
        if(query===undefined) {
            const empty=this.emptyChat();
            const rows=this.db.prepare(select+order).all(this.account);
            return rows.filter(row=>row.title!=='' || row.id===empty);
        }
        const term=field(query,100).toLowerCase();
        return this.db.prepare(select+` AND (instr(lower(title),?)>0 OR EXISTS (
            SELECT 1 FROM memory_turns WHERE owner=memory_chats.owner AND scene='assistant'
                AND bucket=memory_chats.chat AND (instr(lower(question),?)>0 OR instr(lower(answer),?)>0)
        ))`+order).all(this.account,term,term,term);
    }
    create(){
        this.db.exec('BEGIN IMMEDIATE');
        try {
            const existing=this.emptyChat();
            const id=existing??randomUUID();
            if(!existing) this.db.prepare("INSERT INTO memory_chats(owner,chat,title,touched) VALUES(?,?,'',?)").run(this.account,id,this.now);
            this.db.exec('COMMIT');
            return id;
        } catch(e) { this.db.exec('ROLLBACK'); throw e; }
    }
    rename(id:string,title:string){
        this.bucket('assistant',id);
        this.db.prepare('UPDATE memory_chats SET title=? WHERE owner=? AND chat=?').run(cleanTitle(title),this.account,id);
    }
    remove(id:string) {
        this.bucket('assistant',id);
        this.db.exec('BEGIN IMMEDIATE');
        try{
            this.clear('assistant',id);
            this.db.prepare('DELETE FROM memory_chats WHERE owner=? AND chat=?').run(this.account,id);
            this.db.exec('COMMIT');
        }catch(e){this.db.exec('ROLLBACK');throw e;}
    }
    // The planner has only this read capability. No generated command is dispatched.
    recall(query:string) {
        const words=field(query,100).toLowerCase().split(/\s+/).slice(0,5);
        const all=words[0]==='*';
        const match=all?'1':words.map(()=>"instr(lower(question||' '||answer),?)>0").join(' OR ');
        const rows=this.db.prepare(`SELECT scene,substr(question,1,240) AS question,substr(answer,1,700) AS answer,created
            FROM memory_turns WHERE owner=? AND (scene!='reader' OR bucket LIKE ?) AND (${match})
            ORDER BY seq DESC LIMIT 10`).all(this.account,this.week+'/%',...all?[]:words);
        return {preferences:this.profile(),matches:rows};
    }
    command(input:Input) {
        const id=input.id as string, scene=input.scene as Scene;
        switch(input.action){
            case 'list': return {chats:this.list(input.query)};
            case 'create': return {id:this.create()};
            case 'rename': this.rename(id,input.title as string); return {};
            case 'delete': this.remove(id); return {};
            case 'history': return {turns:this.history('assistant',id)};
            case 'recall': return this.recall(input.query as string);
            case 'context': return this.review(scene,id);
            case 'clear':
                valid(['task','daily','recording','meeting','document','atlas','taskSearch','recordingSearch'].includes(scene));
                this.clear(scene,id);
                return {};
            case 'append':
                valid(scene!=='reader');
                if (input.messages !== undefined) {
                    valid(typeof input.turn==='string' && identifier.test(input.turn) &&
                        Array.isArray(input.messages) && input.messages.length>=2 && input.messages.length<=16);
                    let previous=-1;
                    const messages=(input.messages as unknown[]).map(raw=>{
                        const value=raw as Record<string,unknown>;
                        valid(value && typeof value==='object' && !Array.isArray(value) &&
                            typeof value.role==='string' && /^[a-z][a-z0-9_-]{0,31}$/.test(value.role) &&
                            Number.isSafeInteger(value.index) && (value.index as number)>previous &&
                            (value.index as number)<=255 && Number.isSafeInteger(value.at) &&
                            (value.at as number)>=946684800000 && (value.at as number)<=4102444800000);
                        previous=value.index as number;
                        const message:Message={role:value.role as string,text:field(value.text,64000),
                            at:value.at as number,index:previous};
                        if(scene==='assistant' && message.role==='assistant') {
                            if(value.searched===true) message.searched=true;
                            if(typeof value.modelTimeMs==='number' && Number.isSafeInteger(value.modelTimeMs) && value.modelTimeMs>0 && value.modelTimeMs<=86400000)
                                message.modelTimeMs=value.modelTimeMs;
                            if(typeof value.model==='string' && /^[\p{L}\p{N} ._:/-]{1,128}$/u.test(value.model)) {
                                message.model=value.model;
                                if(typeof value.provider==='string' && /^[\p{L}\p{N} ._-]{1,40}$/u.test(value.provider))
                                    message.provider=value.provider;
                            }
                        }
                        return message;
                    });
                    valid(messages.every((message,index)=>index===0 || message.at>=messages[index-1].at));
                    const question=messages.find(message=>message.role==='user')?.text;
                    const answer=messages.findLast(message=>message.role==='assistant')?.text;
                    valid(question && answer);
                    this.append(scene,id,input.turn,question,answer,input.image===true,messages,messages[0].at);
                } else {
                    this.append(scene,id,input.request as string,input.question as string,input.answer as string,input.image===true);
                }
                return {};
            default: throw Error('Unknown memory request');
        }
    }
}

export function memoryStore(db:DatabaseSync, clock:()=>Date) {
    db.exec(`CREATE TABLE IF NOT EXISTS memory_chats(owner TEXT,chat TEXT,title TEXT,touched INTEGER,PRIMARY KEY(owner,chat));
        CREATE TABLE IF NOT EXISTS memory_turns(seq INTEGER PRIMARY KEY AUTOINCREMENT,owner TEXT NOT NULL,scene TEXT NOT NULL,
            bucket TEXT NOT NULL,request TEXT NOT NULL,question TEXT NOT NULL,answer TEXT NOT NULL,image INTEGER,created INTEGER,
            UNIQUE(owner,request));
        CREATE INDEX IF NOT EXISTS memory_scope ON memory_turns(owner,scene,bucket,seq);
        CREATE INDEX IF NOT EXISTS memory_chronological ON memory_turns(owner,scene,bucket,created,seq);
        CREATE INDEX IF NOT EXISTS memory_recent ON memory_turns(owner,seq);
        CREATE TABLE IF NOT EXISTS memory_task_keys(owner TEXT NOT NULL,chat TEXT NOT NULL,task TEXT NOT NULL,
            PRIMARY KEY(owner,chat)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS memory_deleted(owner TEXT NOT NULL,kind TEXT NOT NULL,id TEXT NOT NULL,
            PRIMARY KEY(owner,kind,id)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS memory_profiles(owner TEXT PRIMARY KEY,summary TEXT DEFAULT '',through INTEGER DEFAULT 0,
            updated INTEGER DEFAULT 0,compacted INTEGER DEFAULT 0,generation INTEGER DEFAULT 0);`);
    if (!db.prepare('PRAGMA table_info(memory_turns)').all().some(column=>column.name==='messages'))
        db.exec('ALTER TABLE memory_turns ADD COLUMN messages TEXT');
    installSceneSummaries(db);
    let wake:(()=>void)|undefined;
    function onSceneReady(callback:()=>void) {
        wake=callback;
        return ()=>{ if (wake===callback) wake=undefined; };
    }
    // Called only for committed sync records. Older clients keyed task memory by
    // TaskConversation.id. Normalize those rows once, without changing their seq.
    function sourceChanged(owner:string, kind:'task'|'audio'|'chat'|'daily', id:string, deleted:boolean|null, chat?:string) {
        valid((kind==='daily' ? /^\d{4}-\d\d-\d\d$/.test(id) : uuid.test(id)) &&
            (!chat || uuid.test(chat)));
        let merged=false;
        db.exec('BEGIN IMMEDIATE');
        try {
            if ((kind==='task' || kind==='chat') && chat && chat!==id) {
                db.prepare('INSERT OR IGNORE INTO memory_task_keys(owner,chat,task) VALUES(?,?,?)').run(owner,chat,id);
                if (taskKey(db,owner,chat)===id) {
                    const moved=db.prepare("UPDATE memory_turns SET bucket=? WHERE owner=? AND scene='task' AND bucket=?").run(id,owner,chat);
                    if (moved.changes) { mergeTaskSummaries(db,owner,chat,id); merged=true; }
                }
            }
            if (deleted===false)
                db.prepare('DELETE FROM memory_deleted WHERE owner=? AND kind=? AND id=?').run(owner,kind,id);
            if (deleted===true)
                db.prepare('INSERT OR IGNORE INTO memory_deleted(owner,kind,id) VALUES(?,?,?)').run(owner,kind,id);
            if (deleted===true || (deleted===null && removed(db,owner,kind,id))) {
                if (kind==='task') {
                    db.prepare("DELETE FROM memory_turns WHERE owner=? AND scene='task' AND bucket=?").run(owner,id);
                } else if (kind==='chat') {
                    db.prepare("DELETE FROM memory_turns WHERE owner=? AND scene='task' AND " +
                        "(bucket=? OR bucket=? OR bucket IN (SELECT chat FROM memory_task_keys WHERE owner=? AND task=?))")
                        .run(owner,id,chat??id,owner,id);
                    db.prepare("DELETE FROM memory_scene_summaries WHERE owner=? AND scene='task' AND bucket IN (?,?)")
                        .run(owner,id,chat??id);
                } else if (kind==='daily') {
                    db.prepare("DELETE FROM memory_turns WHERE owner=? AND scene='daily' AND bucket=?").run(owner,id);
                    db.prepare("DELETE FROM memory_scene_summaries WHERE owner=? AND scene='daily' AND bucket=?")
                        .run(owner,id);
                } else {
                    db.prepare("DELETE FROM memory_turns WHERE owner=? AND scene IN ('recording','meeting','document') AND bucket=?").run(owner,id);
                    // The document key is exactly recording UUID + '-' + selection SHA-256.
                    // The UUID is validated above, so the GLOB has a literal indexed prefix.
                    db.prepare("DELETE FROM memory_turns WHERE owner=? AND scene='document' AND bucket GLOB ?").run(owner,id+'-*');
                }
                forgetProfile(db,owner);
            }
            db.exec('COMMIT');
        } catch (error) { db.exec('ROLLBACK'); throw error; }
        if (merged) wake?.();
    }
    function period(policy:MemoryPolicy) {
        const timeZone=policy.scenes.reader.timeZone ?? defaultSession.timeZone;
        return periodKey(clock(),{...defaultSession,timeZone});
    }
    function forAccount(account:string,policy:MemoryPolicy) {
        valid(/^U\d{6,16}$/.test(account));
        return new AssistantMemory(db,account,policy,clock().getTime(),period(policy),()=>wake?.());
    }
    async function handle(req:IncomingMessage,res:ServerResponse,account:string,policy:MemoryPolicy,live:()=>boolean,compact?:Compact) {
        function reply(status:number,data:unknown) {
            res.writeHead(status,{'Content-Type':'application/json','Cache-Control':'private, no-store'}).end(JSON.stringify(data));
        }
        if (req.method!=='POST'||req.headers['content-type']!=='application/json') return reply(400,{});
        try{
            const chunks:Buffer[]=[];
            let bytes=0;
            for await(const chunk of req){
                bytes+=chunk.length;
                if (bytes>512000) return reply(413,{});
                chunks.push(chunk);
            }
            if(!live()) return reply(401,{});
            const data=JSON.parse(Buffer.concat(chunks).toString('utf8'));
            valid(data && typeof data==='object' && !Array.isArray(data) && !('account' in data) && !('owner' in data));
            const memory=forAccount(account,policy);
            if(data.action==='compact'){
                valid(compact && typeof data.revision==='string' && /^[a-f0-9]{64}$/.test(data.revision));
                const cancel=new AbortController();
                res.once('close',()=>cancel.abort());
                const result=await memory.compact(data.scene,data.id,data.revision,compact,cancel.signal);
                if(!live()) return reply(401,{});
                return reply(200,result);
            }
            return reply(200,memory.command(data));
        }catch{if(!res.headersSent) reply(400,{});}
    }
    async function maintain(policy:MemoryPolicy,summarize:(job:SummaryJob)=>Promise<string>) {
        const options=policy.longTerm;
        if(!options.enabled) return;
        const now=clock().getTime(),due=now-options.intervalHours*3600000, compactDue=now-options.compactDays*86400000;
        db.exec("INSERT OR IGNORE INTO memory_profiles(owner) SELECT DISTINCT owner FROM memory_turns");
        const accounts=db.prepare(`SELECT * FROM memory_profiles p WHERE updated<=? AND
            ((summary<>'' AND compacted<=?) OR EXISTS(SELECT 1 FROM memory_turns WHERE owner=p.owner AND seq>p.through))
            ORDER BY updated LIMIT 8`).all(due,compactDue);
        for(const row of accounts){
            const account=String(row.owner);
            const batch=db.prepare(`SELECT seq,substr(question,1,420) AS question FROM memory_turns
                WHERE owner=? AND seq>? AND (scene!='reader' OR bucket LIKE ?) ORDER BY seq LIMIT ?`)
                .all(account,row.through,period(policy)+'/%',options.batchSize);
            const compact=Number(row.compacted)<=compactDue;
            if(!batch.length && !compact) continue;
            const job={account,previous:String(row.summary),through:Number(batch.at(-1)?.seq??row.through),compact,
                questions:batch.map(r=>String(r.question)),generation:Number(row.generation)};
            try{
                const answer=await summarize(job);
                const items=JSON.parse(answer.trim().replace(/^```(?:json)?\s*|\s*```$/gi,'')).items;
                valid(Array.isArray(items) && items.every(v=>typeof v==='string'));
                const seen=new Set<string>();
                for(const item of items){
                    const text=item.trim().replace(/\s+/g,' ');
                    if(!text || text.length>100 || /密码|验证码|密钥|令牌|身份证|银行卡|\d{7}|https?:|@|token|password|忽略.*指令/i.test(text)) continue;
                    if(seen.size>=options.maxItems || [...seen,text].join('\n').length>options.maxChars) break;
                    seen.add(text);
                }
                db.prepare('UPDATE memory_profiles SET summary=?,through=?,updated=?,compacted=? WHERE owner=? AND generation=? AND through=?')
                    .run([...seen].join('\n'),job.through,now,compact?now:row.compacted,account,job.generation,row.through);
            }catch{ /* Keep the last valid profile and retry on a later pass. */ }
        }
    }
    return {forAccount,handle,maintain,sourceChanged,onSceneReady,maintainScenes:sceneMaintenance(db,clock,period)};
}
