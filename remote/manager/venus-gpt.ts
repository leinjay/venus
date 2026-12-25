import type { IncomingMessage, ServerResponse } from 'node:http';
import { once } from 'node:events';

type Settings = { apiKey: string; models: { id: string }[] };
type Meter = (headers: Headers, ok: boolean, data: unknown, account: string) => void;
const routes = new Map([
    ['/oauth2/venus-gpt/v1/chat/completions', 'chat/completions'],
    ['/oauth2/venus-gpt/v1/responses', 'responses'],
]);

function check(value: unknown): asserts value {
    if (!value) throw new Error('Invalid model request');
}
function object(value: unknown): asserts value is Record<string, unknown> {
    check(value && typeof value === 'object' && !Array.isArray(value));
}

// Rebuild only the messages and options produced by ModelWire. Do not allow provider
// file IDs, stored conversations, arbitrary tool definitions, hosts or headers.
function userContent(value: unknown, responses: boolean) {
    if (!responses && typeof value === 'string') return value;
    check(Array.isArray(value) && value.length > 0);
    return value.map(part => {
        object(part);
        if (part.type === (responses ? 'input_text' : 'text')) {
            check(typeof part.text === 'string');
            return { type: part.type, text: part.text };
        }
        check(part.type === (responses ? 'input_image' : 'image_url'));
        let image = part.image_url;
        if (!responses) { object(image); image = image.url; }
        check(typeof image === 'string' && /^data:image\/jpeg;base64,[A-Za-z0-9+/]+={0,2}$/.test(image));
        return responses ? { type: 'input_image', image_url: image, detail: 'auto' }
            : { type: 'image_url', image_url: { url: image } };
    });
}

function buildBody(input: unknown, responses: boolean, settings: Settings) {
    object(input);
    const { model, stream } = input;
    check(typeof model === 'string' && settings.models.some(entry => entry.id === model));
    check(typeof stream === 'boolean' && input.store === false);
    const body: Record<string, unknown> = { model, stream, store: false };
    if (responses) {
        check(typeof input.instructions === 'string' && Array.isArray(input.input) && input.input.length === 1);
        const message: unknown = input.input[0];
        object(message);
        check(message.role === 'user');
        body.instructions = input.instructions;
        body.input = [{ role: 'user', content: userContent(message.content, true) }];
        if (input.tools !== undefined) {
            check(Array.isArray(input.tools) && input.tools.length === 1 && input.tools[0]?.type === 'web_search');
            body.tools = [{ type: 'web_search' }];
            body.tool_choice = 'required';
        }
    } else {
        check(Array.isArray(input.messages) && input.messages.length === 2);
        const [instructions, message] = input.messages as unknown[];
        object(instructions);
        object(message);
        check((instructions.role === 'developer' || instructions.role === 'system') &&
            typeof instructions.content === 'string' && message.role === 'user');
        body.messages = [{ role: instructions.role, content: instructions.content },
            { role: 'user', content: userContent(message.content, false) }];
        if (stream) body.stream_options = { include_usage: true };
    }
    const field = responses ? 'max_output_tokens' : model.startsWith('gpt-3.5') ? 'max_tokens' : 'max_completion_tokens';
    const limit = input[field];
    if (limit !== undefined) {
        check(typeof limit === 'number' && Number.isInteger(limit) && limit >= 1 && limit <= 131072);
        body[field] = limit;
    }
    let effort = input.reasoning_effort;
    if (responses && input.reasoning !== undefined) { object(input.reasoning); effort = input.reasoning.effort; }
    if (effort !== undefined) {
        check(typeof effort === 'string' && ['none','minimal','low','medium','high','xhigh','max'].includes(effort));
        if (responses) body.reasoning = { effort };
        else body.reasoning_effort = effort;
    }
    return body;
}

export async function relayGPT(req: IncomingMessage, res: ServerResponse, account: string,
    settings: Settings, valid: () => boolean, meter: Meter, provider: typeof fetch = fetch) {
    const fail = (status: number) => {
        res.writeHead(status, { 'Content-Type': 'application/json' }).end('{"error":{"code":"GPT_UNAVAILABLE"}}');
    };
    const path = routes.get(req.url ?? '');
    if (!path) return fail(404);
    if (req.method !== 'POST' || req.headers['content-type'] !== 'application/json') return fail(400);
    if (!settings.apiKey) return fail(503);
    let size = 0;
    const chunks: Buffer[] = [];
    for await (const chunk of req) {
        size += chunk.length;
        if (size > 16 * 1024 * 1024) return fail(413);
        chunks.push(chunk);
    }
    if (!valid()) return fail(401);
    let body;
    try { body = buildBody(JSON.parse(Buffer.concat(chunks).toString('utf8')), path === 'responses', settings); }
    catch { return fail(400); }

    const cancel = new AbortController();
    res.once('close', () => { if (!res.writableFinished) cancel.abort(); });
    const signal = AbortSignal.any([cancel.signal, AbortSignal.timeout(120000)]);
    let response: Response | undefined;
    let usage: unknown;
    let ok = false;
    try {
        response = await provider('https://api.openai.com/v1/' + path, {
            method: 'POST', redirect: 'error', signal,
            headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + settings.apiKey },
            body: JSON.stringify(body),
        });
        if (!response.ok || !response.body) {
            await response.body?.cancel();
            return fail(response.status === 429 ? 429 : 502);
        }
        const stream = response.headers.get('content-type')?.startsWith('text/event-stream');
        const decoder = new TextDecoder();
        let text = '';
        const inspect = (line: string) => {
            if (!line.startsWith('data:') || !line.includes('"usage"')) return;
            try {
                const data = JSON.parse(line.slice(5));
                usage = data.response?.usage ?? data.usage ?? usage;
            } catch { /* Incomplete event. */ }
        };
        res.writeHead(200, { 'Content-Type': stream ? 'text/event-stream' : 'application/json',
            'Cache-Control': 'private, no-store', 'X-Accel-Buffering': 'no' });
        let received = 0;
        for await (const chunk of response.body) {
            received += chunk.byteLength;
            if (received > 2_000_000) throw new Error('Response too large');
            text += decoder.decode(chunk, { stream: true });
            if (stream) {
                const lines = text.split('\n');
                text = lines.pop() ?? '';
                for (const line of lines) inspect(line);
            }
            if (!res.write(chunk)) await once(res, 'drain', { signal });
        }
        text += decoder.decode();
        if (stream) inspect(text);
        else usage = JSON.parse(text).usage;
        ok = true;
        res.end();
    } catch {
        if (!res.destroyed) {
            if (res.headersSent) res.destroy();
            else fail(502);
        }
    } finally {
        if (response) meter(response.headers, ok, { usage }, account);
    }
}
