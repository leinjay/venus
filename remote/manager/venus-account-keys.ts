import { createCipheriv, createECDH, hkdfSync, randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { allowDeviceKey, readPolicy } from './ai-policy.ts';
import { join } from 'node:path';

// The gateway checks the live session and origin. Bind each encrypted response to
// the requested service, account, session CSRF token and ephemeral device key.
export function accountEnvelope(accountId: string, csrf: string, form: URLSearchParams,
                                scope: 'venus-model-keys-v1' | 'venus-atlas-key-v1' | 'venus-aliyun-key-v1', load: () => object) {
    const expanded = scope === 'venus-model-keys-v1' && form.get('catalog') === '2';
    if (form.size !== (expanded ? 4 : 3) || form.get('accountId') !== accountId || form.get('csrf') !== csrf) {
        return { status: 403, body: {} };
    }
    const recipient = Buffer.from(form.get('device') ?? '', 'base64url');
    if (recipient.length !== 65 || recipient[0] !== 4) return { status: 400, body: {} };
    const ephemeral = createECDH('prime256v1');
    const publicKey = ephemeral.generateKeys();
    let secret: Buffer;
    try { secret = ephemeral.computeSecret(recipient); }
    catch { return { status: 400, body: {} }; }

    const info = Buffer.from(scope + '/' + accountId);
    const key = hkdfSync('sha256', secret, Buffer.from(csrf), info, 32);
    const nonce = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', Buffer.from(key), nonce);
    cipher.setAAD(info);
    try {
        const payload = JSON.stringify(load());
        const box = Buffer.concat([nonce, cipher.update(payload, 'utf8'), cipher.final(), cipher.getAuthTag()]);
        return { status: 200, body: { publicKey: publicKey.toString('base64'), box: box.toString('base64') } };
    } catch {
        return { status: 503, body: {} };
    }
}

export function atlasKeyEnvelope(folder: string, accountId: string, csrf: string, form: URLSearchParams) {
    return accountEnvelope(accountId, csrf, form, 'venus-atlas-key-v1', () => {
        const raw = readFileSync(join(folder, 'alimap.json'), 'utf8').replace(/^\uFEFF/, '');
        const config = JSON.parse(raw.replace(/,\s*}\s*$/, '}'));
        const amap = typeof config?.apiKey === 'string' ? config.apiKey.trim() : '';
        if (!/^[0-9a-f]{32}$/i.test(amap)) throw new Error('Invalid AMap configuration');
        return { amap };
    });
}

export function aliyunKeyEnvelope(folder: string, accountId: string, csrf: string, form: URLSearchParams) {
    return accountEnvelope(accountId, csrf, form, 'venus-aliyun-key-v1', () => {
        if (!allowDeviceKey(readPolicy(folder))) throw new Error('Device key disabled');
        const raw = readFileSync(join(folder, 'alicloud.json'), 'utf8').replace(/^\uFEFF/, '');
        const config = JSON.parse(raw.replace(/,\s*}\s*$/, '}'));
        const aliyun = typeof config?.apiKey === 'string' ? config.apiKey.trim() : '';
        if (!/^[\x21-\x7e]{8,1024}$/.test(aliyun)) throw new Error('Invalid Aliyun configuration');
        return { aliyun };
    });
}
