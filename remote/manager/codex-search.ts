import type { mobileSettings } from './ai-settings.ts';
import type { GPTConversations } from './venus-gpt-conversation.ts';

// The only capability a search thread receives. The gateway binds its query before
// starting the thread. Neither the model nor the tool arguments can change it.
export const publicSearchTool = {
    type: 'function', name: 'venus_public_search',
    description: '检索当前已核准的公开关键词。无需参数，仅调用一次。',
    inputSchema: { type: 'object', properties: {}, required: [], additionalProperties: false },
};

export function isolatedSearchCall(threadId: string, turnId: string, lookup: () => Promise<string>) {
    let used = false;
    return async (params: any) => {
        const args = params?.arguments;
        if (used || params?.threadId !== threadId || params.turnId !== turnId ||
            params.tool !== publicSearchTool.name || params.namespace != null ||
            !args || typeof args !== 'object' || Array.isArray(args) || Object.keys(args).length) {
            throw new Error('Search request denied');
        }
        used = true;
        const text = await lookup();
        return { success: true, contentItems: [{ type: 'inputText', text }] };
    };
}

export function codexSearch(settings: Awaited<ReturnType<typeof mobileSettings>>, conversations: GPTConversations) {
    const {codex, runtime, models} = settings;
    if (!codex || !runtime) return;
    return {
        models: models.map(entry => entry.id),
        run(model: string, query: string, signal: AbortSignal, publicSearch: () => Promise<string>) {
            const selected = models.find(entry => entry.id === model);
            if (!selected || !codex.models.includes(model)) throw new Error('Unsupported model');
            return conversations.oneShot({
                executable: codex.executable, pool: runtime.pool, sandbox: runtime.sandbox, model,
                effort: selected.efforts.includes('low') ? 'low' : selected.efforts[0], fast: false,
                prompt: query, publicSearch, signal,
                instructions: '必须先调用一次 venus_public_search，参数为 {}。根据检索摘要和关键词，挑选相关可靠的来源，优先官方。只输出来源在 sources 中的序号 JSON 数组，从 1 开始，例如 [2,1]。没有可用资料就输出 []。禁止输出链接或其他文字。',
            });
        },
    };
}
