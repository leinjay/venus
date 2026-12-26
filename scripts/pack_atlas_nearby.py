"""Split published Atlas areas into smaller read-only SQLite files for slow links.

Existing area IDs and areas.json remain unchanged. Publish the new SQLite files
before shipping the generated catalog in the app. Never reuse a release's IDs.
"""
import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile


def location(cell):
    """Morton order of 0.025 degree tiles. Mirrored by AtlasRegionIndex.swift."""
    lat, lon = divmod(cell, 100000)
    x, y = lon // 5, lat // 5
    return sum(((x >> n & 1) | (y >> n & 1) << 1) << (2*n) for n in range(13))


def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def write_part(dest, number, metadata, rows, refs, batches, end):
    target = dest / f'area-{number}.sqlite'
    with tempfile.TemporaryDirectory(dir=dest) as stage:
        tmp = Path(stage) / 'part'
        db = sqlite3.connect(tmp)
        try:
            db.executescript("""
                pragma page_size=2048;
                pragma journal_mode=off;
                pragma synchronous=off;
                create table metadata(key text primary key,value text not null);
                create table batches(size integer not null,data blob not null);
                create table ids(cell integer not null,ref integer not null,primary key(cell,ref)) without rowid;
                create view features as select cell,size,data from ids join batches on batches.rowid=ids.ref;
            """)
            db.executemany('insert into metadata values (?,?)', metadata)
            db.executemany('insert into batches(rowid,size,data) values(?,?,?)',
                           ((r,*batches[r]) for r in sorted(refs)))
            db.executemany('insert into ids values(?,?)', sorted(rows))
            db.commit()
        finally:
            db.close()
        digest = sha(tmp)
        if target.exists():
            if sha(target) != digest:
                raise ValueError(f'Changed immutable package {target}')
        else:
            tmp.rename(target)
        return dict(end=end, id=number, bytes=target.stat().st_size, sha256=digest)


def split(source, dest, parent, target, base):
    path = source / f"area-{parent['id']}.sqlite"
    if path.stat().st_size != parent['bytes'] or sha(path) != parent['sha256']:
        raise ValueError(f'Invalid parent file {path}')
    db = sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)
    tiles = defaultdict(list)
    try:
        metadata = db.execute('select key,value from metadata').fetchall()
        batches = {r:(n,data) for r,n,data in db.execute('select rowid,size,data from batches')}
        order = {}
        for cell, ref in db.execute('select cell,ref from ids'):
            tile = cell // 500000 * 10000 + cell % 100000 // 5
            if tile not in order:
                order[tile] = location(cell)
            tiles[order[tile]].append((cell,ref))
    finally:
        db.close()
    parts, rows, refs, size = [], [], set(), 0
    def emit():
        if len(parts) >= 10000:
            raise ValueError('too many parts')
        number = base + 10000 * parent['id'] + len(parts)
        parts.append(write_part(dest, number, metadata, rows, refs, batches, end))
    for key, entries in sorted(tiles.items()):
        if size >= target:
            emit()
            rows, refs, size = [], set(), 0
        end = key
        rows.extend(entries)
        size += 14 * len(entries)
        for _, ref in entries:
            if ref not in refs:
                refs.add(ref)
                size += 8 + len(batches[ref][1])
    if rows:
        emit()
    if not parts:
        raise ValueError(f'Empty area {path}')
    return dict(**parent, parts=parts)


def build(source, dest, catalog, target=320*1024, base=1000000):
    manifest = json.loads((source / 'areas.json').read_bytes())
    assert manifest['schema'] == 1 and target > 0
    parents = manifest['files']
    assert base > max(item['id'] for item in parents)
    dest.mkdir(parents=True, exist_ok=True)
    result = []
    with ThreadPoolExecutor(max_workers=3) as workers:
        for item in workers.map(lambda p: split(source, dest, p, target, base), parents):
            result.append(item)
            if len(result) % 25 == 0:
                print(len(result), '/', len(parents), flush=True)
    data = dict(version=source.name, schema=1, files=result)
    encoded = json.dumps(data,separators=(',',':')).replace(']},{"id":',']},\n{"id":')
    catalog.write_bytes((encoded + '\n').encode('utf8'))
    parts = [part for item in result for part in item['parts']]
    print(len(parts), 'parts,', sum(p['bytes'] for p in parts), 'bytes')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('dest', type=Path)
    parser.add_argument('catalog', type=Path)
    parser.add_argument('--base', type=int, default=1000000)
    args = parser.parse_args()
    build(args.source,args.dest,args.catalog,base=args.base)
