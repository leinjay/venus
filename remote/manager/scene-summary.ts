import type { DatabaseSync } from 'node:sqlite';
import { scopes, type MemoryPolicy, type Scene } from './memory-policy.ts';

export type SceneBatch = {
    scene:Scene; previous:string; turns:{question:string;answer:string}[];
};
type Key=[string,Scene,string];

export function installSceneSummaries(db:DatabaseSync) {
    // The first upgrade counts rows via memory_scope. Never rescan raw history on a timer.
    const cols=db.prepare("PRAGMA table_info(memory_scene_summaries)").all();
    if (cols.some(col=>col.name==='covered')) return;
    if (cols.length) {
        // through is a global sequence number. Count the old prefix inside each
        // object exactly once so a legacy partial batch aligns to the next multiple.
        db.exec('BEGIN IMMEDIATE');
        try {
            db.exec(`ALTER TABLE memory_scene_summaries ADD COLUMN covered INTEGER NOT NULL DEFAULT 0;
                UPDATE memory_scene_summaries AS s SET covered=(
                    SELECT count(*) FROM memory_turns t
                    WHERE t.owner=s.owner AND t.scene=s.scene AND t.bucket=s.bucket AND t.seq<=s.through
                ),next_at=0 WHERE through>0;`);
            db.exec('COMMIT');
        } catch (error) { db.exec('ROLLBACK'); throw error; }
        return;
    }
    db.exec('BEGIN IMMEDIATE');
    try {
        db.exec(`CREATE TABLE memory_scene_summaries(
            owner TEXT NOT NULL, scene TEXT NOT NULL, bucket TEXT NOT NULL,
            generation TEXT NOT NULL DEFAULT (hex(randomblob(16))),
            summary TEXT NOT NULL DEFAULT '', through INTEGER NOT NULL DEFAULT 0,
            covered INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL, next_at INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(owner,scene,bucket)
        ) WITHOUT ROWID;
        CREATE INDEX memory_pending ON memory_scene_summaries(scene,pending);
        INSERT INTO memory_scene_summaries(owner,scene,bucket,pending)
            SELECT owner,scene,bucket,count(*) FROM memory_turns GROUP BY owner,scene,bucket;
        CREATE TRIGGER memory_summary_append AFTER INSERT ON memory_turns BEGIN
            INSERT INTO memory_scene_summaries(owner,scene,bucket,pending)
            VALUES(NEW.owner,NEW.scene,NEW.bucket,1)
            ON CONFLICT(owner,scene,bucket) DO UPDATE SET pending=pending+1;
        END;
        -- All current clear paths delete entire buckets. Invalidate their checkpoints
        -- in the same statement, including source deletion and reader week rollover.
        CREATE TRIGGER memory_summary_clear AFTER DELETE ON memory_turns BEGIN
            DELETE FROM memory_scene_summaries WHERE owner=OLD.owner AND scene=OLD.scene AND bucket=OLD.bucket;
        END;`);
        db.exec('COMMIT');
    } catch (error) { db.exec('ROLLBACK'); throw error; }
}

// Rebuild from originals when two old task identifiers are merged. A partial
// summary of either side cannot safely represent the combined sequence.
export function mergeTaskSummaries(db:DatabaseSync,owner:string,chat:string,task:string) {
    db.prepare("DELETE FROM memory_scene_summaries WHERE owner=? AND scene='task' AND bucket IN (?,?)").run(owner,chat,task);
    db.prepare(`INSERT INTO memory_scene_summaries(owner,scene,bucket,pending)
        SELECT owner,scene,bucket,count(*) FROM memory_turns WHERE owner=? AND scene='task' AND bucket=?
        GROUP BY owner,scene,bucket`).run(owner,task);
}

// Reserve K complete batches plus the partial tail. A global sequence number
// includes other objects, so only per-object counts enter the calculation.
function targetCoverage(policy:MemoryPolicy,scene:Scene,total:number) {
    const width=policy.scenes[scene].turns;
    return Math.max(0,total-total%width-width*(policy.sceneSummary?.keepRecentBatches??1));
}

export function sceneSummaryDue(db:DatabaseSync,policy:MemoryPolicy,...key:Key) {
    const row=db.prepare('SELECT covered,pending FROM memory_scene_summaries WHERE owner=? AND scene=? AND bucket=?').get(...key);
    return !!row && Number(row.covered)!==targetCoverage(policy,key[1],Number(row.covered)+Number(row.pending));
}

export function readSceneSummary(db:DatabaseSync,policy:MemoryPolicy,...key:Key) {
    const options=policy.sceneSummary;
    if (!options?.enabled) return;
    const row=db.prepare(`SELECT summary,through,covered,pending FROM memory_scene_summaries
        WHERE owner=? AND scene=? AND bucket=?`).get(...key);
    if (!row) return;
    // The old policy could summarize one batch too far. Never hide that batch
    // while waiting for the background worker to rebuild from retained originals.
    const total=Number(row.covered)+Number(row.pending);
    if (Number(row.covered)>targetCoverage(policy,key[1],total)) {
        return {text:'',through:0,pending:total};
    }
    return {text:String(row.summary).slice(0,options.maxChars),through:Number(row.through),pending:Number(row.pending)};
}

export function sceneMaintenance(db:DatabaseSync,clock:()=>Date,week:(policy:MemoryPolicy)=>string) {
    let active=false;
    // A return value is the time of the next pending attempt. No value means idle.
    return async function maintainScenes(policy:MemoryPolicy,summarize:(batch:SceneBatch)=>Promise<string>) {
        const options=policy.sceneSummary;
        if (active || !options?.enabled) return;
        active=true;
        try {
            const currentWeek=week(policy)+'/';
            const scenes=Object.keys(scopes) as Scene[];
            const ready=db.prepare(`WITH limits(scene,turns) AS (VALUES `+scenes.map(()=>'(?,?)').join(',')+`)
                SELECT owner,s.scene,bucket,generation,next_at FROM memory_scene_summaries s JOIN limits l ON s.scene=l.scene
                WHERE covered<>max(0,covered+pending-((covered+pending)%turns)-turns*?)
                  AND (s.scene!='reader' OR bucket LIKE ?)
                ORDER BY next_at,owner,s.scene,bucket LIMIT ?`);
            const params=[...scenes.flatMap(scene=>[scene,policy.scenes[scene].turns]),options.keepRecentBatches??1,currentWeek+'%'];
            const jobs=ready.all(...params,options.maxObjectsPerRun);
            for (const job of jobs) {
                if (Number(job.next_at)>clock().getTime()) break;
                const scene=job.scene as Scene;
                const key:Key=[String(job.owner),scene,String(job.bucket)];
                let row=db.prepare(`SELECT through,covered,pending,summary,generation FROM memory_scene_summaries
                    WHERE owner=? AND scene=? AND bucket=? AND generation=?`).get(...key,job.generation);
                if (!row || (scene==='reader' && currentWeek!==week(policy)+'/')) continue;
                const limit=policy.scenes[scene].turns;
                const target=targetCoverage(policy,scene,Number(row.covered)+Number(row.pending));
                if (Number(row.covered)>target) {
                    // An overextended summary cannot be split. Invalidate old writers
                    // and replay only the prefix that is still eligible.
                    row=db.prepare(`UPDATE memory_scene_summaries SET generation=hex(randomblob(16)),
                        pending=pending+covered,covered=0,summary='',through=0,next_at=0
                        WHERE owner=? AND scene=? AND bucket=? AND generation=? AND through=?
                        RETURNING through,covered,pending,summary,generation`).get(...key,job.generation,row.through);
                    if (!row) continue;
                }
                if (Number(row.covered)>=target) continue;
                const count=limit-(Number(row.covered)%limit);
                const guard=[...key,row.generation,row.through];
                let through=Number(row.through),remaining=count;
                let summary=String(row.summary).slice(0,options.maxChars);
                try {
                    // Long batches may need multiple calls. Commit only after the
                    // entire boundary succeeds, never expose an intermediate summary.
                    while (remaining) {
                        const turns:SceneBatch['turns']=[];
                        let chars=0;
                        const rows=db.prepare(`SELECT seq,question,answer FROM memory_turns
                            WHERE owner=? AND scene=? AND bucket=? AND seq>? ORDER BY seq LIMIT ?`).iterate(...key,through,remaining);
                        for (const turn of rows) {
                            const question=String(turn.question),answer=String(turn.answer);
                            chars+=question.length+answer.length;
                            if (chars>options.maxInputChars) break;
                            turns.push({question,answer});
                            through=Number(turn.seq);
                        }
                        if (!turns.length) throw Error('Incomplete scene batch');
                        summary=(await summarize({scene,previous:summary,turns})).trim();
                        if (!summary || summary.length>options.maxChars) throw Error('Invalid scene summary');
                        if (!db.isOpen) return;
                        if (scene==='reader' && currentWeek!==week(policy)+'/') break;
                        if (!db.prepare(`SELECT 1 FROM memory_scene_summaries
                            WHERE owner=? AND scene=? AND bucket=? AND generation=? AND through=?`).get(...guard)) break;
                        remaining-=turns.length;
                    }
                    if (remaining) continue;
                    db.prepare(`UPDATE memory_scene_summaries SET summary=?,through=?,covered=covered+?,pending=pending-?,next_at=?
                        WHERE owner=? AND scene=? AND bucket=? AND generation=? AND through=?`)
                        .run(summary,through,count,count,clock().getTime(),...guard);
                } catch {
                    if (!db.isOpen) return;
                    db.prepare(`UPDATE memory_scene_summaries SET next_at=?
                        WHERE owner=? AND scene=? AND bucket=? AND generation=? AND through=?`)
                        .run(clock().getTime()+(options.retrySeconds??60)*1000,...guard);
                }
            }
            const next=ready.get(...params,1);
            return next ? Number(next.next_at) : undefined;
        } finally {active=false;}
    };
}
