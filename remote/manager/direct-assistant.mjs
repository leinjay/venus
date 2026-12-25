import { readFileSync } from 'node:fs';
import { join } from 'node:path';

// App-only actions are deliberately unknown to old Managers. A stale deployment
// must reject them instead of forwarding a domestic request on the user's behalf.
export function directAssistantChanges(folder) {
    const changes = [];
    function patch(name, marker, edits) {
        const file = join(folder, name);
        const raw = readFileSync(file, 'utf8');
        if (raw.includes(marker)) return;
        let next = raw.replaceAll('\r\n', '\n');
        for (const [before, after] of edits) {
            if (next.split(before).length !== 2) throw new Error('Unsupported Manager version in ' + name);
            next = next.replace(before, () => after);
        }
        changes.push([file, raw.includes('\r\n') ? next.replaceAll('\n', '\r\n') : next]);
    }
    patch('assistant-openai.ts', 'export function readAnswer(', [
        ['function readAnswer(', 'export function readAnswer('],
    ]);
    patch('assistant-provider.ts', 'VENUS_DEVICE_REQUIRED', [
        ['notify?: Notify;', 'onDevice?: boolean; notify?: Notify;'],
        ['    const result = await askResponses({ ...request, ...backup,', `    if (request.onDevice) {
        // Only the prompt and model choices, never settings, headers or credentials.
        const device = { model: backup.model, input: request.messages, instructions: request.instructions,
            effort, search: !!options.search };
        const reply = failure(424, 'VENUS_DEVICE_REQUIRED');
        Object.assign(reply.body, { device });
        return reply;
    }
    const result = await askResponses({ ...request, ...backup,`],
    ]);
    patch('assistant.ts', 'venusDeviceAction', [
        ['import { failure, renderAnswer,', 'import { failure, readAnswer, renderAnswer,'],
        ['type Payload = { page: string }', 'type Payload = { page: string; onDevice?: boolean; deviceOutput?: unknown }'],
        ['        return validRequest(value) ? value : null;', `        if (value && typeof value === 'object' && 'action' in value) {
            const venusDeviceAction = value.action;
            if (venusDeviceAction === 'appAsk' || venusDeviceAction === 'appListen') {
                const normalized = { ...value, action: venusDeviceAction === 'appAsk' ? 'ask' : 'listen', onDevice: true };
                return validRequest(normalized) ? normalized : null;
            }
            if ('onDevice' in value || 'deviceOutput' in value) return null;
        }
        return validRequest(value) ? value : null;`],
        ['    const busy = new Set<string>();', `    const busy = new Set<string>();
    const pendingDevice = new Map<string, { digest: string; expires: number; model: string }>();`],
        ["accountId = 'system', cancel?: AbortSignal)", "accountId = 'system', cancel?: AbortSignal, onDevice = false)"],
        ['            fetchResponse, accountId, cancel,','            fetchResponse, accountId, cancel, onDevice,'],
        ['                }, accountId, signal);', '                }, accountId, signal, input.onDevice);'],
        ['            const answer = await askWithFallback(settings, {', `            const binding = input.onDevice ? digest(JSON.stringify({ ...input, deviceOutput: undefined })) : '';
            const submitted = input.deviceOutput !== undefined;
            const pending = submitted ? pendingDevice.get(thread) : undefined;
            if (submitted && (!pending || pending.digest !== binding || pending.expires < Date.now() ||
                pending.model !== settings.aliyun?.model)) return failure(409, 'THREAD_CHANGED');
            const parsed = submitted ? readAnswer(input.deviceOutput, !!input.search) : undefined;
            if (submitted && (!parsed || parsed.text.length > 64000 || parsed.citations.length > 128))
                return failure(400, 'INVALID_REQUEST');
            const answer = parsed && pending ? { ...parsed, model: pending.model, provider: 'aliyun' as const,
                effort: input.effort === 'max' ? 'xhigh' : input.effort } : await askWithFallback(settings, {
                onDevice: input.onDevice,`],
        ["            if ('status' in answer) return answer;", `            if ('status' in answer) {
                if (input.onDevice && answer.status === 424 && settings.aliyun) {
                    for (const [id, item] of pendingDevice) if (item.expires < Date.now()) pendingDevice.delete(id);
                    if (pendingDevice.size >= 512) return failure(429, 'RATE_LIMITED');
                    pendingDevice.set(thread, { digest: binding, expires: Date.now() + 300000, model: settings.aliyun.model });
                }
                return answer;
            }
            pendingDevice.delete(thread);`],
    ]);
    return changes;
}
