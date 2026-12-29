import { accountEnvelope } from './venus-account-keys.ts';
import { allowDeviceKey, domesticCatalog, enabledPurpose, readPolicy, venusModels } from './ai-policy.ts';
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
        const aliyun = aliyunKey(folder);
        if (form.get('catalog') !== '2') return { models, aliyun };
        const policy = readPolicy(folder);
        if (!policy || !enabledPurpose(policy, 'venusGPTChat') || !allowDeviceKey(policy))
            throw new Error('Model not configured');
        const defaultModel = policy.purposes.venusGPTChat.defaultModel!;
        const gptOptions = Object.fromEntries(venusModels(policy)
            .filter(model => models.includes(model.id))
            .map(model => [model.id, { efforts: model.efforts, fast: model.fast === true }]));
        if (!models.includes(defaultModel) || Object.keys(gptOptions).length !== models.length)
            throw new Error('Model not configured');
        return { models, aliyun, defaultModel, gptOptions, ...domesticCatalog(policy, folder),
            transcriptionModels: policy.purposes.venusTranscription.models };
    });
}
