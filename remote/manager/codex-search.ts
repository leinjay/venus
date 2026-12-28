import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync, symlinkSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';

export type SearchProgress = { stage: 'searching' | 'sources'; count?: number };
export type SearchSource = { title: string; url: string };
export type SearchReply = { text: string; sources: SearchSource[] };
type Result = { title?: unknown; url?: unknown; ref_id?: unknown; snippet?: unknown };
type Policy = {
    enabled:boolean;
    sources:{codex:{enabled:boolean;executable:string;pool?:{maxConcurrent:number};models:string[]};
        aliyun:{chatModels:string[]}};
    purposes:{venusWebSearch:{enabled:boolean;source:string;model?:string;effort?:string};
        venusGPTChat:{enabled:boolean;models?:string[]};
        venusDomesticChat:{enabled:boolean;models?:string[]}};
};

export function verifiedSources(results: unknown[], answer: string): SearchSource[] {
    const found = new Map<string, { source: SearchSource; ref?: string }>();
    for (const result of results.slice(0, 80) as Result[]) {
        if (!result || typeof result !== 'object' || typeof result.url !== 'string' || result.url.length > 2048) continue;
        let url: URL;
        try { url = new URL(result.url); } catch { continue; }
        if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.href.length > 2048 ||
            found.has(url.href)) continue;
        const title = typeof result.title === 'string' ? result.title.replace(/\s+/g, ' ').trim() : '';
        found.set(url.href, { source: { title: [...(title || url.hostname)].slice(0, 120).join(''), url: url.href },
            ref: typeof result.ref_id === 'string' ? result.ref_id : undefined });
    }
    const entries = [...found.values()];
    const cited = entries.filter(entry => entry.ref && answer.includes(entry.ref));
    return [...cited, ...entries.filter(entry => !cited.includes(entry))].slice(0, 6).map(entry => entry.source);
}

// Only validated public keywords reach this fresh, temporary Codex process.
// Ordinary Venus conversations remain in the stricter tool-free worker.
export async function nativeCodexSearch(executable: string, model: string, effort: string, query: string,
    signal: AbortSignal, onProgress: (progress: SearchProgress) => void = () => {}): Promise<SearchReply> {
    signal.throwIfAborted();
    const dir = mkdtempSync(join(tmpdir(), 'venus-public-search-'));
    let child: ReturnType<typeof spawn> | undefined;
    try {
        symlinkSync(join(homedir(), '.codex', 'auth.json'), join(dir, 'auth.json'));
        const args = ['exec', '--web-search', 'live', '--json', '--ephemeral', '--skip-git-repo-check',
            '--sandbox', 'read-only', '--no-subagents', '-c', 'features.shell_tool=false',
            '-c', 'features.apps=false', '-c', 'features.multi_agent=false',
            '--model', model, '--effort', effort, '-C', dir,
            '只处理本轮公开关键词。只调用一次 Codex 原生实时网页搜索，不打开网页、不使用其他工具。关键词：' + query];
        child = spawn(executable, args, {
            cwd: dir, env: { CODEX_HOME: dir, TMPDIR: dir, PATH: '/usr/bin:/bin', LANG: 'en_US.UTF-8' },
            stdio: ['ignore', 'pipe', 'ignore'],
        });
        const process = child;
        const results: unknown[] = [];
        let searched = false, size = 0;
        const cancel = () => process.kill('SIGKILL');
        signal.addEventListener('abort', cancel, { once: true });
        try {
            await new Promise<void>((resolve, reject) => {
                process.once('error', reject);
                process.once('close', code => searched ? resolve() : reject(new Error('Codex search unavailable')));
                createInterface({ input: process.stdout! }).on('line', line => {
                    size += line.length;
                    if (size > 2_000_000) return cancel();
                    let event: any;
                    try { event = JSON.parse(line); } catch { return; }
                    if (event.type === 'item.started' && event.item?.type === 'web_search')
                        onProgress({ stage: 'searching' });
                    if (!searched && event.type === 'item.completed' && event.item?.type === 'web_search' &&
                        Array.isArray(event.item.results)) {
                        results.push(...event.item.results.slice(0, 30));
                        const sources = verifiedSources(results, '');
                        onProgress({ stage: 'sources', count: sources.length });
                        if (sources.length) { searched = true; cancel(); }
                    }
                });
            });
        } finally { signal.removeEventListener('abort', cancel); }
        signal.throwIfAborted();
        const sources = verifiedSources(results, '');
        if (!searched || !sources.length) throw new Error('Codex search returned no verified sources');
        const text = sources.map((source, index) => {
            const item = (results as Result[]).find(result => result?.url === source.url);
            const snippet = typeof item?.snippet === 'string' ? item.snippet.replace(/\s+/g, ' ').trim() : '';
            return `[${index + 1}] ${source.title}: ${[...snippet].slice(0, 420).join('')}`;
        }).join('\n');
        return { text: [...text].slice(0, 5000).join(''), sources };
    } finally {
        child?.kill('SIGKILL');
        rmSync(dir, { recursive: true, force: true });
    }
}

let active = 0;
export function codexSearch(policy: Policy | undefined) {
    if (!policy?.enabled || !policy.sources.codex.enabled || !policy.purposes.venusWebSearch.enabled ||
        policy.purposes.venusWebSearch.source !== 'codex') return;
    const source = policy.sources.codex, purpose = policy.purposes.venusWebSearch;
    const maxConcurrent = source.pool?.maxConcurrent ?? 4;
    return {
        gptModels: policy.purposes.venusGPTChat.enabled ? policy.purposes.venusGPTChat.models ?? [] : [],
        domesticModels: policy.purposes.venusDomesticChat.enabled ?
            policy.purposes.venusDomesticChat.models ?? policy.sources.aliyun.chatModels : [],
        async run(query: string, signal: AbortSignal, progress?: (event: SearchProgress) => void) {
            if (active >= maxConcurrent) throw new Error('Codex search capacity reached');
            active++;
            try { return await nativeCodexSearch(source.executable, purpose.model!, purpose.effort ?? 'low', query, signal, progress); }
            finally { active--; }
        },
    };
}
