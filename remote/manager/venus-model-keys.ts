import { accountEnvelope } from './venus-account-keys.ts';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

function aliyunKey(folder: string) {
    const raw = readFileSync(join(folder, 'alicloud.json'), 'utf8').replace(/^\uFEFF/, '');
    // The existing Windows config accepts a trailing comma after its last property.
    const config = JSON.parse(raw.replace(/,\s*}\s*$/, '}'));
    const key = typeof config.apiKey === 'string' ? config.apiKey.trim() : '';
    if (!/^[\x21-\x7e]{8,1024}$/.test(key)) throw new Error('Model not configured');
    return key;
}

export function modelKeyEnvelope(folder: string, accountId: string, csrf: string, form: URLSearchParams, models: string[]) {
    return accountEnvelope(accountId, csrf, form, 'venus-model-keys-v1', () => {
        if (!models.length) throw new Error('Model not configured');
        return { models, aliyun: aliyunKey(folder) };
    });
}
