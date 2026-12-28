"""Publish the same curated lessons as the reader, behind the existing Venus login."""
import argparse
import base64
import gzip
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import NamedTemporaryFile

LOCATION = """        location = /venus_perspective/data/lessons {
            auth_request /_gateway_auth/venus;
            limit_except GET { deny all; }
            default_type application/json;
            alias app/venus_perspective/dist/lessons.json;
            add_header Cache-Control "private, no-cache" always;
            add_header X-Content-Type-Options nosniff always;
        }

"""
PUBLISH = """// Native clients receive the same filtered lessons as the browser.
const nativeFile = new URL('lessons.json', homepage);
const nativeTmp = new URL('.lessons-' + randomUUID() + '.tmp', homepage);
try {
    await writeFile(nativeTmp, JSON.stringify(lessons), {flag: 'wx', mode: 0o600});
    await rename(nativeTmp, nativeFile);
} finally {
    await rm(nativeTmp, {force: true});
}
"""


def install(root, local_gateway=False):
    app = root / 'app/venus_perspective'
    publisher = app / 'src/publish-english.ts'
    config = root / 'config/nginx/nginx-macos.conf'
    html = (app / 'dist/index.html').read_text()
    payload = re.search(r'<script id="english-lessons" type="application/octet-stream">([A-Za-z0-9+/=]+)</script>', html)
    if not payload:
        raise ValueError('Missing published lessons')
    data = gzip.decompress(base64.b64decode(payload[1]))
    lessons = json.loads(data)
    if not isinstance(lessons, list) or not lessons or not all('standard' in item['levels'] for item in lessons):
        raise ValueError('Invalid published lessons')
    changes = {app / 'dist/lessons.json': data}
    location, publish = LOCATION, PUBLISH
    if local_gateway or b'// Local gateway copy' in publisher.read_bytes() or b'# Local gateway copy' in config.read_bytes():
        cache = Path.home() / 'Library/Application Support/VenusRemotes/lessons.json'
        if any(c in str(cache) for c in '$"\\\r\n'):
            raise ValueError('Unsupported gateway path')
        cache.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        if cache.is_symlink() or cache.parent.is_symlink():
            raise ValueError('Expected a local gateway directory')
        changes[cache] = data
        location = LOCATION.replace('alias app/venus_perspective/dist/lessons.json;',
                                    f'alias "{cache}"; # Local gateway copy')
        publish = """// Native clients receive the same filtered lessons as the browser.
// Local gateway copy
if (!lessons.length) throw new Error('No English lessons to publish');
const nativeData = JSON.stringify(lessons);
for (const nativeFile of [new URL('lessons.json', homepage), new URL(GATEWAY_URL)]) {
    const nativeTmp = new URL('.lessons-' + randomUUID() + '.tmp', nativeFile);
    try {
        await writeFile(nativeTmp, nativeData, {flag: 'wx', mode: 0o600});
        await rename(nativeTmp, nativeFile);
    } finally {
        await rm(nativeTmp, {force: true});
    }
}
""".replace('GATEWAY_URL', json.dumps(cache.as_uri()))
    for path, marker, addition, desired in [
        (publisher, 'const payload = gzipSync(', PUBLISH, publish),
        (config, '        location = /venus_perspective {', LOCATION, location),
    ]:
        raw = path.read_bytes()
        newline = '\r\n' if b'\r\n' in raw else '\n'
        original = addition.replace('\n', newline).encode()
        patch = desired.replace('\n', newline).encode()
        if patch in raw:
            continue
        if raw.count(original) == 1:
            changes[path] = raw.replace(original, patch)
            continue
        if raw.count(marker.encode()) != 1 or patch.splitlines()[0] in raw:
            raise ValueError(f'Unexpected layout in {path}')
        changes[path] = raw.replace(marker.encode(), patch + marker.encode())
    nginx = [root / 'macos/runtime/nginx/nginx', '-p', str(root)+'/', '-c',
             'config/nginx/nginx-macos.conf', '-e', 'log/nginx/error.log']
    originals = {path: path.read_bytes() if path.exists() else None for path in changes}
    try:
        for path, content in changes.items():
            if content != originals[path]:
                replace(path, content)
        subprocess.run([root / 'macos/runtime/node/bin/node', '--check', publisher], check=True)
        subprocess.run([*nginx, '-t'], check=True)
        if config in changes:
            subprocess.run([*nginx, '-s', 'reload'], check=True)
    except Exception:
        for path, content in originals.items():
            if content is None:
                path.unlink(missing_ok=True)
            else:
                replace(path, content)
        raise
    print('Published lesson count:', len(lessons))


def replace(path, value):
    with NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(value)
    os.replace(f.name, path)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('root', type=Path)
    parser.add_argument('--local-gateway', action='store_true',
                        help='Publish a private copy on the Mac startup volume for Nginx.')
    args = parser.parse_args()
    install(args.root.resolve(), args.local_gateway)
