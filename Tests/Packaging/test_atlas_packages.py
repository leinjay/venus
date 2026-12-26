import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

from scripts.pack_atlas_nearby import build, location


class NearbyAtlasTests(unittest.TestCase):
    def test_round_trip_and_shared_batches(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            source = root / 'test-version'
            source.mkdir()
            parent = source / 'area-7.sqlite'
            db = sqlite3.connect(parent)
            db.executescript("""
                create table metadata(key text primary key,value text);
                insert into metadata values('license','ODbL');
                create table batches(size integer,data blob);
                insert into batches values(3,X'123456'),(1,X'78');
                create table ids(cell integer, ref integer);
                insert into ids values(684021780,1),(684021781,1),(684021790,1),(684021790,2);
            """)
            db.close()
            digest = hashlib.sha256(parent.read_bytes()).hexdigest()
            manifest = {'schema':1,'files':[dict(id=7,tiles=[1710544],bytes=parent.stat().st_size,sha256=digest)]}
            (source/'areas.json').write_text(json.dumps(manifest), encoding='utf8')
            catalog = root/'regions.json'
            for _ in range(2):
                build(source, root/'parts', catalog, target=1)
            result = json.loads(catalog.read_bytes())
            parts = result['files'][0]['parts']
            self.assertEqual([p['end'] for p in parts], [19079824,19079828])
            self.assertEqual(location(684021780),parts[0]['end'])
            for i, part in enumerate(parts):
                path = root/'parts'/f"area-{part['id']}.sqlite"
                self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), part['sha256'])
                self.assertEqual(path.stat().st_size, part['bytes'])
                db = sqlite3.connect(path)
                try:
                    self.assertEqual(db.execute('select count(*) from features').fetchone()[0], 2)
                    self.assertEqual(db.execute('select count(*) from batches').fetchone()[0], i+1)
                    self.assertEqual(db.execute('select value from metadata').fetchone()[0], 'ODbL')
                finally:
                    db.close()
            self.assertEqual(hashlib.sha256(parent.read_bytes()).hexdigest(), digest)
