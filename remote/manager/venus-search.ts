import type { IncomingMessage, ServerResponse } from 'node:http';
import type { SearchProgress, SearchReply } from './codex-search.ts';

type Codex = {
    gptModels: string[];
    domesticModels: string[];
    run: (query: string, signal: AbortSignal, progress?: (event: SearchProgress) => void) => Promise<SearchReply>;
};

// Reject private material before it can reach a public search process.
function keywords(input: unknown) {
    if (typeof input !== 'string' || input.length > 160 || !/^[\p{L}\p{M}\p{N} .+#_-]+$/u.test(input)) return;
    const query = input.trim().replace(/ +/g, ' ');
    if (!query || [...query].length > 80 || query.split(' ').length > 12 ||
        /密码|密钥|验证码|身份证|手机号|我的任务|我的录音|家庭住址|api[ _-]?key|bearer|token|(?:sk|tvly)-|(?:\d[ .-]*){7}|[a-z0-9_-]{28,}/i.test(query)) return;
    return query;
}

export async function relayWebSearch(req: IncomingMessage, res: ServerResponse, _account: string,
    valid: () => boolean, provider: () => Codex | undefined) {
    function send(status: number, body: unknown = {}) {
        if (!res.destroyed) res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'private, no-store' })
            .end(JSON.stringify(body));
    }
    if (req.method !== 'POST' || req.headers['content-type'] !== 'application/json') return send(400);
    let input;
    try {
        const chunks: Buffer[] = [];
        let size = 0;
        for await (const chunk of req) {
            size += chunk.length;
            if (size > 1024) return send(413);
            chunks.push(chunk);
        }
        input = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    } catch { return send(400); }
    const query = keywords(input?.query);
    if (!query || typeof input.model !== 'string' || Object.keys(input).length !== 2) return send(400);
    if (!valid()) return send(401);
    const codex = provider();
    if (!codex) return send(503);
    const gpt = req.url === '/oauth2/venus-gpt/v1/web-search';
    if (!(gpt ? codex.gptModels : codex.domesticModels).includes(input.model)) return send(403);

    const cancel = new AbortController();
    res.once('close', () => { if (!res.writableFinished) cancel.abort(); });
    const signal = AbortSignal.any([cancel.signal, AbortSignal.timeout(65_000)]);
    const streaming = req.headers.accept === 'text/event-stream';
    const event = (body: unknown) => {
        if (!res.destroyed) res.write('data: ' + JSON.stringify(body) + '\n\n');
    };
    if (streaming) {
        res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'private, no-store',
            'X-Accel-Buffering': 'no' });
        event({ type: 'start' });
    }
    try {
        const result = await codex.run(query, signal, progress => {
            if (streaming && valid()) event({ type: 'progress', ...progress });
        });
        signal.throwIfAborted();
        if (!valid()) {
            if (streaming) { event({ type: 'error', status: 401 }); res.end(); }
            else send(401);
            return;
        }
        if (streaming) { event({ type: 'complete', ...result }); res.end(); }
        else send(200, result);
    } catch {
        const status = !valid() ? 401 : signal.aborted ? 504 : 502;
        if (streaming) { event({ type: 'error', status }); res.end(); }
        else send(status);
    } finally { cancel.abort(); }
}
