export const scopes = {
    assistant:'conversation', task:'task', daily:'date', taskSearch:'search', recordingSearch:'search',
    recording:'recording', meeting:'recording', document:'recordingSelection', atlas:'plan', reader:'pageWeek',
} as const;
export type Scene = keyof typeof scopes;
export type MemoryPolicy = {
    scenes:Record<Scene,{scope:string;turns:number;historyTurns?:number;desc?:string;period?:'weekly';timeZone?:string}>;
    contextChars:number;
    sceneSummary?:{
        enabled:boolean; source:'codex'; model:string; effort:string;
        keepRecentBatches?:number; retrySeconds?:number; fast?:boolean;
        maxInputChars:number; maxChars:number; maxObjectsPerRun:number;
    };
    compaction?:{
        enabled:boolean; source:'codex'; endpoint:'/responses/compact'; fast?:boolean; model:string; effort:string;
        decisionChars:number; keepRecentTurns:number; maxInputChars:number; summaryChars:number;
    };
    longTerm:{enabled:boolean;model:string;effort:string;intervalHours:number;compactDays:number;maxChars:number;maxItems:number;batchSize:number};
};
export function defaultMemory():MemoryPolicy {
    const counts = {assistant:80,task:64,daily:48,taskSearch:16,recordingSearch:16,recording:48,meeting:32,document:32,atlas:24,reader:48};
    return {
        scenes:Object.fromEntries((Object.keys(scopes) as Scene[]).map(key=>[key,{scope:scopes[key],turns:counts[key]}])) as MemoryPolicy['scenes'],
        contextChars:32000,
        longTerm:{enabled:false,model:'gpt-6.2-sol',effort:'low',intervalHours:24,compactDays:7,maxChars:600,maxItems:10,batchSize:48},
    };
}
export function memoryPolicy(raw:MemoryPolicy|undefined, models:string[], efforts?:string[], fastModels:string[]=[]) {
    if (raw===undefined) return defaultMemory();
    const n=(value:number,min:number,max:number)=>Number.isSafeInteger(value) && value>=min && value<=max;
    const speed=(option:{model:string;fast?:boolean})=>option.fast===undefined || option.fast===false ||
        (option.fast===true && fastModels.includes(option.model));
    const long=raw?.longTerm;
    if (!raw?.scenes || !n(raw.contextChars,1000,32000) || !long || typeof long.enabled!=='boolean' ||
        (long.enabled && (!models.includes(long.model) || !(efforts ?? ['low','medium','high']).includes(long.effort))) ||
        !n(long.intervalHours,1,720) || !n(long.compactDays,1,90) || !n(long.maxChars,100,1500) ||
        !n(long.maxItems,1,20) || !n(long.batchSize,1,100)) throw Error('Invalid ai_memory.json');
    const summary=raw.sceneSummary;
    if (summary!==undefined && (!summary || typeof summary.enabled!=='boolean' || summary.source!=='codex' ||
        !models.includes(summary.model) || !(efforts ?? ['low','medium','high']).includes(summary.effort) ||
        !speed(summary) || !n(summary.maxObjectsPerRun,1,16) ||
        (summary.keepRecentBatches!==undefined && !n(summary.keepRecentBatches,0,8)) ||
        (summary.retrySeconds!==undefined && !n(summary.retrySeconds,1,3600)) ||
        !n(summary.maxInputChars,80000,128000) || !n(summary.maxChars,200,Math.min(8000,raw.contextChars/2))))
        throw Error('Invalid ai_memory.json sceneSummary');
    const c=raw.compaction;
    if (c!==undefined && (!c || typeof c.enabled!=='boolean' || c.source!=='codex' || c.endpoint!=='/responses/compact' ||
        !speed(c) || !models.includes(c.model) || !(efforts ?? ['low','medium','high']).includes(c.effort) ||
        !n(c.decisionChars,1000,raw.contextChars) || !n(c.keepRecentTurns,1,12) ||
        !n(c.maxInputChars,raw.contextChars,128000) || !n(c.summaryChars,200,Math.min(8000,raw.contextChars/2))))
        throw Error('Invalid ai_memory.json compaction');
    if (Object.keys(raw.scenes).length!==Object.keys(scopes).length) throw Error('Invalid memory scenes');
    for (const key of Object.keys(scopes) as Scene[]) {
        const entry=raw.scenes[key];
        if (entry?.historyTurns!==undefined && !n(entry.historyTurns,1,100)) throw Error('Invalid historyTurns '+key);
        if (entry?.scope!==scopes[key] || !n(entry.turns,1,100)) throw Error('Invalid memory scope '+key);
    }
    if (raw.scenes.reader.period!==undefined && raw.scenes.reader.period!=='weekly') throw Error('Invalid reader period');
    new Intl.DateTimeFormat('en',{timeZone:raw.scenes.reader.timeZone ?? 'Asia/Shanghai'});
    return raw;
}
