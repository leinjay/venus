// Support the existing Windows file with a BOM or a comma after the last field.
export function parseAliyunConfig(raw: string) {
    const data = JSON.parse(raw.replace(/^\uFEFF/, '').replace(/,\s*}\s*$/, '}'));
    const apiKey = typeof data?.apiKey === 'string' ? data.apiKey.trim() : '';
    if (!/^[\x21-\x7e]{8,1024}$/.test(apiKey)) throw new Error('Model not configured');
    return { apiKey };
}
