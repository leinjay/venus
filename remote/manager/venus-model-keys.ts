import { createCipheriv, createECDH, hkdfSync, randomBytes } from 'node:crypto';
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

// Called only after the gateway validates the live account, Origin and CSRF token.
// Never serialize either config file or return plaintext credentials to the reverse proxy.
export function modelKeyEnvelope(folder: string, accountId: string, csrf: string, form: URLSearchParams, models: string[]) {
    if (form.size !== 3 || form.get('accountId') !== accountId || form.get('csrf') !== csrf) {
        return { status: 403, body: {} };
    }
    const recipient = Buffer.from(form.get('device') ?? '', 'base64url');
    if (recipient.length !== 65 || recipient[0] !== 4) return { status: 400, body: {} };
    const ephemeral = createECDH('prime256v1');
    const publicKey = ephemeral.generateKeys();
    let secret: Buffer;
    try { secret = ephemeral.computeSecret(recipient); }
    catch { return { status: 400, body: {} }; }

    const info = Buffer.from('venus-model-keys-v1/' + accountId);
    const key = hkdfSync('sha256', secret, Buffer.from(csrf), info, 32);
    const nonce = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', Buffer.from(key), nonce);
    cipher.setAAD(info);
    try {
        if (!models.length) return { status: 503, body: {} };
        const payload = JSON.stringify({ models, aliyun: aliyunKey(folder) });
        const box = Buffer.concat([nonce, cipher.update(payload, 'utf8'), cipher.final(), cipher.getAuthTag()]);
        return { status: 200, body: { publicKey: publicKey.toString('base64'), box: box.toString('base64') } };
    } catch {
        return { status: 503, body: {} };
    }
}
