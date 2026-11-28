#!/usr/bin/env python3
"""Build the offline Atlas approach-lane database from a Geofabrik OSM PBF.

Usage: python -m pip install osmium
       python scripts/build_atlas_lanes.py region.osm.pbf AtlasLanes.sqlite
The database is © OpenStreetMap contributors, licensed under ODbL 1.0.
"""
import argparse
from collections import defaultdict
import json
import math
from pathlib import Path
import sqlite3
import tempfile
import zlib

import osmium

ROAD_TYPES = {
    "motorway", "trunk", "primary", "secondary", "tertiary", "unclassified",
    "residential", "living_street", "service",
    "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
}
DIRECTIONS = {"none", "through", "left", "slight_left", "sharp_left", "right",
              "slight_right", "sharp_right", "reverse", "merge_to_left", "merge_to_right"}
LANE_KEYS = [base + suffix for base in ("lanes", "turn:lanes") for suffix in ("", ":forward", ":backward")]


def permitted_directions(tags):
    if tags.get("highway") not in ROAD_TYPES:
        return ()
    for key in ("motorcar", "motor_vehicle", "vehicle", "access"):
        if key in tags:
            if tags[key] in {"no", "private", "agricultural", "forestry", "customers", "delivery"}:
                return ()
            break
    one = tags.get("oneway:motor_vehicle", tags.get("oneway"))
    if one is None and (tags.get("junction") == "roundabout" or tags.get("highway") == "motorway"):
        one = "yes"
    if one in {"yes", "1", "true"}:
        return (1,)
    if one == "-1":
        return (-1,)
    return (1, -1) if one in {None, "no", "0", "false"} else ()


def lane_layout(tags, direction, oneway):
    suffix = ":forward" if direction == 1 else ":backward"
    count = tags.get("lanes" + suffix, tags.get("lanes") if oneway else None)
    count = int(count) if count and count.isdecimal() and len(count) <= 2 else None
    markings = tags.get("turn:lanes" + suffix)
    if markings is None and oneway and direction == 1:
        markings = tags.get("turn:lanes")
    if any("conditional" in key for key in tags if key.startswith(("lanes", "oneway", "turn:lanes"))):
        return None
    if tags.get("lane_markings") == "no":
        return None
    arrows = [lane.strip() or "none" for lane in markings.split("|")] if markings else []
    if count is None and arrows:
        count = len(arrows)
    if not count or not 2 <= count <= 12:
        return None
    # Generic turn markings do not say which lane is reserved or time restricted.
    restricted = any(key.startswith(("access:lanes", "vehicle:lanes", "motorcar:lanes", "motor_vehicle:lanes",
                                     "psv:lanes", "bus:lanes", "taxi:lanes", "bicycle:lanes", "lanes:psv", "lanes:bus",
                                     "lanes:taxi", "busway", "access:conditional", "motor_vehicle:conditional")) for key in tags)
    if restricted or len(arrows) != count or any(token not in DIRECTIONS for lane in arrows for token in lane.split(";")):
        arrows = []
    if not any(lane != "none" for lane in arrows):
        arrows = []
    return count, arrows


def look_from(points, index, step, meters=24):
    """Return a sample at the same distance on the actual road geometry as the phone."""
    lon, lat = points[index]
    remaining = meters
    for j in range(index + step, len(points) if step > 0 else -1, step):
        new_lon, new_lat = points[j]
        distance = math.hypot((new_lon - lon) * math.cos(math.radians(lat)), new_lat - lat) * 111_200
        if distance >= remaining:
            fraction = remaining / distance
            return lon + (new_lon - lon) * fraction, lat + (new_lat - lat) * fraction
        remaining -= distance
        lon, lat = new_lon, new_lat
    return (lon, lat) if meters - remaining >= 7 else None


def bearing(a, b):
    return round(math.degrees(math.atan2((b[0] - a[0]) * math.cos(math.radians(a[1])), b[1] - a[1]))) % 360


def marked_approach(points, direction):
    """Short, surveyed one-way centerline. Stop short of the junction itself."""
    index = len(points) - 1 if direction == 1 else 0
    lon, lat = points[index]
    samples = []
    for meters in (57, 47, 37, 27, 17, 7):
        point = look_from(points, index, -direction, meters)
        if point:
            offset = [round((point[0] - lon) * 1_000_000), round((point[1] - lat) * 1_000_000)]
            if not samples or samples[-1] != offset:
                samples.append(offset)
    return samples if len(samples) >= 3 else None


def cell_id(lon, lat):
    return math.floor((lat + 90) * 100) * 36_001 + math.floor((lon + 180) * 100)


def build(source, destination):
    with osmium.io.Reader(str(source)) as reader:
        date = reader.header().get("osmosis_replication_timestamp")[:10]
    candidates = set()
    marked_ways = (osmium.FileProcessor(str(source), osmium.osm.WAY)
                   .with_filter(osmium.filter.KeyFilter(*LANE_KEYS)))
    for way in marked_ways:
        tags = dict(way.tags)
        directions = permitted_directions(tags)
        if len(way.nodes) >= 2:
            for direction in directions:
                if lane_layout(tags, direction, len(directions) == 1):
                    candidates.add(way.nodes[-1 if direction == 1 else 0].ref)
    print(f"{len(candidates):,} candidate nodes", flush=True)

    approaches = []
    exits = defaultdict(set)
    with tempfile.TemporaryDirectory() as temp:
        roads = (osmium.FileProcessor(str(source))
                 .with_locations("sparse_file_array," + str(Path(temp) / "nodes"))
                 .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
                 .with_filter(osmium.filter.KeyFilter("highway")))
        for way in roads:
            tags = dict(way.tags)
            directions = permitted_directions(tags)
            if not directions or len(way.nodes) < 2:
                continue
            near = [(i, node.ref) for i, node in enumerate(way.nodes) if node.ref in candidates]
            if not near or not all(node.location.valid() for node in way.nodes):
                continue
            points = [(node.lon, node.lat) for node in way.nodes]
            for i, node in near:
                for direction in directions:
                    after = look_from(points, i, direction)
                    if after:
                        exits[node].add(bearing(points[i], after))
                    if i != (len(points) - 1 if direction == 1 else 0):
                        continue
                    layout = lane_layout(tags, direction, len(directions) == 1)
                    before = look_from(points, i, -direction)
                    if layout and before:
                        pavement = marked_approach(points, direction) if layout[1] and len(directions) == 1 else None
                        approaches.append((node, points[i], before, layout, way.id, pavement))
    tiles = defaultdict(list)
    arrow_count = 0
    for node, center, before, (count, markings), way_id, pavement in approaches:
        heading = bearing(before, center)
        branches = sorted(a for a in exits[node] if abs((a - heading + 180) % 360 - 180) < 163)
        if not branches or (not markings and not any(abs((a - heading + 180) % 360 - 180) >= 20 for a in branches)):
            continue
        record = {"lon": round(center[0], 6), "lat": round(center[1], 6), "heading": heading,
                  "exits": branches, "count": count, "way": way_id}
        if markings:
            record["markings"] = markings
            arrow_count += 1
            if pavement:
                record["approach"] = pavement
        tiles[cell_id(*center)].append(record)

    # The SQLite index reads only nearby tiles. Compress each tile independently with raw DEFLATE.
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        out = Path(temp) / "lanes.sqlite"
        with sqlite3.connect(out) as db:
            db.execute("create table cells (id integer primary key, size integer not null, data blob not null)")
            db.execute("create table metadata (key text primary key, value text not null)")
            db.executemany("insert into metadata values (?, ?)", [("date", date), ("format", "1"),
                           ("license", "ODbL 1.0"), ("copyright", "© OpenStreetMap contributors"),
                           ("source", "https://download.geofabrik.de/"), ("licenseURL", "https://opendatacommons.org/licenses/odbl/1-0/")])
            for key, records in sorted(tiles.items()):
                raw = json.dumps(records, separators=(",", ":")).encode()
                compressor = zlib.compressobj(9, wbits=-15)
                db.execute("insert into cells values (?, ?, ?)", (key, len(raw), compressor.compress(raw) + compressor.flush()))
        out.replace(destination)
    print(f"{date}: {sum(map(len, tiles.values())):,} approaches, {arrow_count:,} with arrows; {destination.stat().st_size:,} bytes", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    build(args.input, args.output)
