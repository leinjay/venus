"""Group AtlasCity.sqlite into geographically adjacent, independently verifiable map packages."""
import argparse
import hashlib
import json
from pathlib import Path
import sqlite3
import tempfile


def morton(tile):
    y, x = divmod(tile, 10000)
    return sum((x >> i & 1) << (2*i) | (y >> i & 1) << (2*i+1) for i in range(12))


def pack(db, folder, target=12*1024*1024):
    folder.mkdir(parents=True, exist_ok=True)
    meta = list(db.execute("select key,value from geo.metadata"))
    tiles = sorted([r[0] for r in db.execute("select distinct tile from parts")], key=morton)
    print("tiles", len(tiles), flush=True)
    files = []
    while tiles:
        index = len(files)
        path = folder / f"area-{index}.sqlite"
        tmp = path.with_suffix(".part")
        output = sqlite3.connect(tmp)
        output.executescript("""
        pragma journal_mode=off;
        pragma synchronous=off;
        create table metadata(key text primary key,value text not null);
        create table batches(size integer not null,data blob not null);
        create table ids(cell integer not null,ref integer not null);
        create view features as select ids.cell as cell,batches.size as size,batches.data as data
            from ids join batches on batches.rowid=ids.ref;
        """)
        output.executemany("insert into metadata values (?,?)",meta)
        group=[]
        while tiles and (not group or tmp.stat().st_size < target):
            tile=tiles.pop()
            group.append(tile)
            refs={}
            ids=[]
            for cell,ref,size,data in db.execute("""
                select p.cell,p.ref,b.size,b.data from parts p
                join batches b on b.rowid=p.ref where p.tile=?
                """,(tile,)):
                ids.append((cell,ref))
                if ref not in refs:
                    refs[ref]=(size,data)
            output.executemany("insert or ignore into batches(rowid,size,data) values (?,?,?)",
                               ((ref,*item) for ref,item in refs.items()))
            output.executemany("insert into ids values (?,?)",ids)
            output.commit()
        output.execute("create index bycell on ids(cell,ref)")
        output.commit()
        output.close()
        tmp.replace(path)
        digest=hashlib.file_digest(path.open('rb'),'sha256').hexdigest()
        files.append(dict(id=index,bytes=path.stat().st_size,sha256=digest,tiles=group))
        print(index,len(group),path.stat().st_size,len(tiles),flush=True)
    manifest = {"schema":1,"files":files}
    (folder / "areas.json").write_text(json.dumps(manifest,separators=(",",":")),encoding="utf8")


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",type=Path)
    parser.add_argument("folder",type=Path)
    args=parser.parse_args()
    with tempfile.TemporaryDirectory() as folder:
        db=sqlite3.connect(Path(folder)/"stage.sqlite")
        db.execute("attach database ? as geo",(str(args.source),))
        db.execute("create table parts(tile integer,cell integer,ref integer)")
        if db.execute("select 1 from geo.sqlite_master where name='ids'").fetchone():
            db.execute("insert into parts select (cell/4000000)*10000+((cell%100000)/40),cell,ref from geo.ids")
        else:
            db.execute("insert into parts select (cell/4000000)*10000+((cell%100000)/40),cell,rowid from geo.features")
            db.execute("create temp view batches as select rowid,size,data from geo.features")
        db.execute("create index tile_ix on parts(tile,ref,cell)")
        db.commit()
        pack(db,args.folder)
        db.close()
