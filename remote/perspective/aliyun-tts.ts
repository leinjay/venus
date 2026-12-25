import { readFileSync } from 'node:fs';

const config = new URL('../../../config/nginx-manager/alicloud.json', import.meta.url);
const endpoint = 'https://dashscope.aliyuncs.com/api/v1/services/audio/tts/SpeechSynthesizer';

function credential() {
    try {
        const contents = readFileSync(config, 'utf8').replace(/^\uFEFF/, '').replace(/,\s*}\s*$/, '}');
        const key = JSON.parse(contents).apiKey?.trim();
        if (typeof key === 'string' && /^[!-~]{8,1024}$/.test(key)) return key;
    } catch { /* Local narration works without a cloud account. */ }
}

export function parseVoices(rows: unknown) {
    if (!Array.isArray(rows)) throw new Error('Invalid voice list');
    const ids = new Set<string>();
    return rows.map(row => {
        if (!Array.isArray(row) || row.length !== 6 || !row.every(v => typeof v === 'string' && v.length <= 128))
            throw new Error('Invalid voice entry');
        const [tier, code, name, gender, languages, style] = row as string[];
        const id = 'aliyun:' + tier + ':' + code;
        const langs = languages.split(',');
        if (!['flash','plus'].includes(tier) || !/^[a-zA-Z0-9._-]+$/.test(code) || !name ||
            !['女','男','儿童'].includes(gender) || !langs.every(lang => ['zh','ja','en'].includes(lang)) || ids.has(id))
            throw new Error('Invalid voice identifier');
        ids.add(id);
        const group = languages === 'en' ? '英文' : gender === '儿童' ? '童声' : '中文' + gender + '声';
        return {id, name, group, langs, style, model:'阿里云 · ' + (tier === 'flash' ? 'Flash' : 'Plus'), tier, code};
    });
}

export type CloudVoice = ReturnType<typeof parseVoices>[number];

function configuredVoices(): CloudVoice[] {
    if (!credential()) return [];
    try {
        const file = new URL('../scripts/aliyun-voices.json', import.meta.url);
        return parseVoices(JSON.parse(readFileSync(file, 'utf8')));
    } catch {
        console.warn('Perspective: invalid Aliyun voice catalogue. Local voices remain available.');
        return [];
    }
}
const catalog = configuredVoices();
export const cloudVoices = catalog.map(({code, ...voice}) => voice);
export const cloudVoice = (id: string) => catalog.find(item => item.id === id);

// A fixed endpoint and inline SSE chunks keep credentials and expiring URLs off the client.
export async function synthesizeCloud(voice: CloudVoice, text: string, rate: number, signal: AbortSignal,
                                      send = fetch, apiKey = credential()) {
    if (!apiKey || !text.trim() || text.length > 512 || !Number.isFinite(rate) || rate < 0.5 || rate > 2)
        throw new Error('Invalid synthesis request');
    const response = await send(endpoint, {
        method:'POST', redirect:'error', signal,
        headers:{ Authorization:'Bearer ' + apiKey, 'Content-Type':'application/json', 'X-DashScope-SSE':'enable' },
        body:JSON.stringify({model:'qwen-audio-3.1-tts-' + voice.tier,
            input:{voice:voice.code, text, rate, format:'mp3', sample_rate:44100}}),
    });
    if (!response.ok || !response.body || !response.headers.get('content-type')?.includes('text/event-stream')) {
        await response.body?.cancel();
        throw new Error('Speech unavailable');
    }
    let pending = '', size = 0, complete = false;
    const chunks: Buffer[] = [];
    const decoder = new TextDecoder();
    function line(value: string) {
        if (!value.startsWith('data:')) return;
        const data = value.slice(5).trim();
        if (!data || data === '[DONE]') return;
        const {output, code} = JSON.parse(data);
        if (code || !output) throw new Error('Speech failed');
        if (output.finish_reason === 'stop') complete = true;
        if (output.audio?.data) chunks.push(Buffer.from(output.audio.data, 'base64'));
    }
    for await (const block of response.body) {
        size += block.byteLength;
        if (size > 12 * 1024 * 1024) throw new Error('Speech response too large');
        const lines = (pending + decoder.decode(block, {stream:true})).split('\n');
        pending = lines.pop()!;
        for (const value of lines) line(value);
    }
    line(pending + decoder.decode());
    const audio = Buffer.concat(chunks);
    if (!complete || audio.length < 300 || !(audio.toString('ascii', 0, 3) === 'ID3' ||
        (audio[0] === 255 && (audio[1] & 0xe0) === 0xe0))) throw new Error('Incomplete MP3');
    return audio;
}
