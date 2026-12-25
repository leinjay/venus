#!/usr/bin/env python3
"""Build AtlasCity.sqlite from Geofabrik's China PBF using pyosmium.

The derived database is © OpenStreetMap contributors, ODbL 1.0.
Rows are raw DEFLATE batches of JSON arrays, indexed by 0.005-degree cell.
Record: OSM way id, type, height or width (dm), lane count, one-way,
then alternating longitude and latitude (microdegrees, WGS84).
"""
import argparse
from collections import defaultdict
import gc
import json
import math
from pathlib import Path
import sqlite3
import tempfile
import zlib

import osmium

WIDTHS = {"motorway": 12, "trunk": 11, "primary": 10, "secondary": 9,
          "tertiary": 8, "unclassified": 6, "residential": 6,
          "living_street": 5, "service": 4, "pedestrian": 5}
WIDTHS.update({k + "_link": 5 for k in ("motorway", "trunk", "primary", "secondary", "tertiary")})


def number(raw):
    try:
        n = float(raw.strip().removesuffix("m"))
        return n if math.isfinite(n) and n > 0 else 0
    except (ValueError, AttributeError):
        return 0


def attributes(t, closed):
    if t.get("tunnel") in ("yes", "building_passage") or t.get("location") == "underground":
        return
    if closed and t.get("building") not in (None, "no", "construction", "ruins"):
        height = number(t.get("height")) or number(t.get("building:levels")) * 3.1
        return 0, round(min(height, 700) * 10), 0, 0
    road = t.get("highway")
    if road in WIDTHS and t.get("area") != "yes":
        one = t.get("oneway", "yes" if road == "motorway" or t.get("junction") == "roundabout" else "no")
        direction = -1 if one == "-1" else int(one in ("yes", "1", "true"))
        count = number(t.get("lanes"))
        if not count and not direction and t.get("lanes:forward") and t.get("lanes:backward"):
            count = number(t["lanes:forward"]) + number(t["lanes:backward"])
        if not (1 <= count <= 12 and int(count) == count) or "lanes:conditional" in t or t.get("lane_markings") == "no":
            count = 0
        width = number(t.get("width")) or (count * 3.35 if count else WIDTHS[road])
        return 1, round(min(60, max(2, width)) * 10), int(count), direction
    if closed and t.get("natural") == "water":
        return 2, 0, 0, 0
    if closed and (t.get("leisure") in ("park", "garden") or t.get("landuse") == "grass"):
        return 3, 0, 0, 0


def cells(points):
    cols = range(min(points[::2]) // 5000, max(points[::2]) // 5000 + 1)
    rows = range(min(points[1::2]) // 5000, max(points[1::2]) // 5000 + 1)
    if len(cols) * len(rows) > 36:
        return
    for col in cols:
        for row in rows:
            yield row * 100000 + col


def build(source, destination):
    with osmium.io.Reader(str(source)) as reader:
        date = reader.header().get("osmosis_replication_timestamp")[:10]
    with tempfile.TemporaryDirectory(dir=destination.parent, ignore_cleanup_errors=True) as tmp:
        out = Path(tmp) / "city.sqlite"
        with sqlite3.connect(out) as db:
            db.execute("pragma journal_mode=off")
            db.execute("pragma synchronous=off")
            db.execute("create table features (cell integer, size integer, data blob)")
            db.execute("create table metadata (key text primary key, value text not null)")
            db.executemany("insert into metadata values (?,?)",
                           [("date", date), ("license", "© OpenStreetMap contributors · ODbL 1.0"),
                            ("source", "https://download.geofabrik.de/asia/china.html"), ("schema", "1")])
            buckets = defaultdict(list)
            counts = [0] * 4
            def flush():
                for cell, rows in buckets.items():
                    for i in range(0, len(rows), 256):
                        raw = json.dumps(rows[i:i+256], separators=(",", ":")).encode()
                        db.execute("insert into features values (?,?,?)",
                                   (cell, len(raw), zlib.compress(raw, 3)[2:-4]))
                db.commit()
                buckets.clear()
            ways = (osmium.FileProcessor(str(source))
                    .with_locations("sparse_file_array," + str(Path(tmp) / "nodes"))
                    .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
                    .with_filter(osmium.filter.KeyFilter("highway", "building", "leisure", "natural", "landuse")))
            for index, way in enumerate(ways):
                if index % 100000 == 0:
                    flush()
                    print(index, counts, out.stat().st_size, flush=True)
                if len(way.nodes) < 2:
                    continue
                attr = attributes(dict(way.tags), way.is_closed())
                if not attr:
                    continue
                points = []
                for node in way.nodes:
                    loc = node.location
                    if not loc.valid():
                        points.clear()
                        break
                    points.extend((round(loc.x / 10), round(loc.y / 10)))
                if len(points) < 4 or (attr[0] != 1 and not 8 <= len(points) <= 1200):
                    continue
                counts[attr[0]] += 1
                # Split long roads, retaining the shared endpoint of each fragment.
                step = 40 if attr[0] == 1 else len(points)
                for offset in range(0, len(points)-2, step):
                    piece = points[offset:offset+step+2]
                    record = [way.id * 10000 + offset, *attr, *piece]
                    for cell in cells(piece):
                        buckets[cell].append(record)
            del ways
            gc.collect()
            flush()
            db.execute("create index features_cell on features(cell)")
            db.commit()
        db.close()
        out.replace(destination)
        print(date, counts, destination.stat().st_size, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    build(args.source, args.destination)
