"""Select four distinct, locally playable ELLLO lessons with English transcripts."""
import hashlib
import json
import re
import subprocess
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from time import monotonic

import httpx

import english_daily as daily
import english_media as media

START = date(2026, 12, 27)
SLOTS = {"support": "A2", "standard": "B1", "stretch": "B1", "extra-0": "A2"}


def entries(report):
    return {**report.get("levels", {}), **{
        f"extra-{i}": item for i, item in enumerate(report.get("listeningExtras", []))
    }}


def recording(material):
    lines = material.get("transcript")
    if not (isinstance(lines, list) and lines and all(isinstance(s, str) and s.strip() for s in lines)):
        return None
    text = "\n".join(lines)
    if len(re.findall(r"[A-Za-z]+(?:['’][A-Za-z]+)*", text)) < 50:
        return None
    if not daily.publisher_url(material.get("url", "")) or not daily.lesson_audio(material.get("audioUrl", "")):
        return None
    return hashlib.sha256(text.encode()).hexdigest()


def playable(folder, name):
    if not media.exists(folder, name, "mp3"):
        return False
    file = folder / name
    if hashlib.sha256(file.read_bytes()).hexdigest() != name[:-4]:
        return False
    try:
        result = subprocess.run([
            media.get_ffmpeg_exe(), "-nostdin", "-v", "error", "-xerror", "-progress", "pipe:1",
            "-i", str(file), "-map", "0:a:0", "-f", "null", "-",
        ], timeout=15, capture_output=True, text=True, check=True)
        return any(int(us) >= 10_000_000 for us in re.findall(r"^out_time_us=(\d+)", result.stdout, re.M))
    except (OSError, subprocess.SubprocessError):
        return False


def replay(report, folder):
    result = {}
    urls, files, texts = set(), set(), set()
    items = entries(report)
    if {key: item.get("level") for key, item in items.items()} != SLOTS or report.get("media"):
        raise ValueError("Expected two A2 and two B1")
    for item in items.values():
        clip = item["listening"]
        digest = recording(clip)
        audio = clip.get("audioFile")
        if not digest or not playable(folder, audio):
            raise ValueError("Missing English transcript or playable recording")
        source = clip["audioUrl"]
        if source in result or clip["url"] in urls or audio in files or digest in texts:
            raise ValueError("Duplicate daily listening")
        urls.add(clip["url"])
        files.add(audio)
        texts.add(digest)
        result[source] = {"audioFile": audio, "digest": digest}
    return result


def save_replay(report, folder):
    path = folder / (report["date"] + ".replay.json")
    tracks = replay(report, folder)
    if not path.exists() or json.loads(path.read_text()) != tracks:
        daily.write_lesson(path, tracks, replace=True)


def archived(report, folder):
    path = folder / (report["date"] + ".replay.json")
    tracks = json.loads(path.read_text()) if path.exists() else {}
    for key, item in entries(report).items():
        clip = item["listening"]
        track = tracks.get(clip.get("audioUrl"), {})
        digest = recording(clip)
        if not digest or (track and track.get("digest") != digest):
            continue
        file = track.get("audioFile") or clip.get("audioFile")
        if media.exists(folder, file, "mp3"):
            yield key, item["level"], {**clip, "audioFile": file}


def select(http, day, past, existing, folder):
    folder.mkdir(parents=True, exist_ok=True)
    chosen = {}
    used = {item["listening"]["url"] for report in past for item in entries(report).values()}
    recent = {daily.topic_of(r["levels"]["standard"]["listening"]["title"]["en"]) for r in past[-3:]}
    seen_urls, seen_files, seen_texts = set(), set(), set()

    def accept(key, clip):
        digest = recording(clip)
        if not digest or clip["url"] in seen_urls or digest in seen_texts:
            return
        audio = clip.get("audioFile")
        if not audio:
            try:
                audio = media.download(http, clip["audioUrl"], "mp3", folder)
            except (httpx.HTTPError, OSError, ValueError, KeyError):
                return
        if audio in seen_files or not playable(folder, audio):
            return
        chosen[key] = {**clip, "audioFile": audio}
        seen_urls.add(clip["url"])
        seen_files.add(audio)
        seen_texts.add(digest)
        recent.add(daily.topic_of(clip["title"]["en"]))

    if existing:
        for key, level, clip in archived(existing, folder):
            if SLOTS.get(key) == level:
                accept(key, clip)

    # Leave time for the scheduler to finish publication even if the publisher is slow.
    deadline = monotonic() + 150
    with ThreadPoolExecutor(max_workers=6) as pool:
        levels = list(dict.fromkeys(level for key, level in SLOTS.items() if key not in chosen))
        indexes = {level: pool.submit(daily.live_urls, http, level) for level in levels}
        grammar = pool.submit(daily.live_urls, http, "B1", index=daily.ELLLO + "/index-B1.htm",
                              pattern=re.compile(r"/grammar/B1-\d+[-_][^/]+\.html?$", re.I)) if "B1" in levels else None
        for level in levels:
            missing = [key for key, value in SLOTS.items() if value == level and key not in chosen]
            rows = daily.order_candidates(indexes[level].result(), day)
            rows.sort(key=lambda row: daily.topic_of(row[1]) in recent)
            fresh = [url for url, _ in rows if url not in used and url not in seen_urls and "/english/" in url]
            if level == "B1":
                # The Views index includes embed-only lessons. Grammar Talks also offers full MP3s.
                talks = [url for url, _ in daily.order_candidates(grammar.result(), day) if url not in used]
                fresh[2:2] = talks
            for offset in range(0, min(24, len(fresh)), 6):
                if not missing or monotonic() >= deadline:
                    break
                batch = pool.map(lambda url: daily.listening_source(http, url), fresh[offset:offset+6])
                candidates = [s for s in batch if s and s["players"].get("audioUrl") and s["url"] not in used]
                candidates.sort(key=lambda s: (daily.topic_of(s["title"]) in recent, not s["american"]))
                for source in candidates:
                    if not missing or monotonic() >= deadline:
                        break
                    key = missing[0]
                    tier = "support" if key == "extra-0" else key
                    accept(key, daily.listening_packet(source, None, tier))
                    if key in chosen:
                        missing.pop(0)

    # If offline or out of new lessons, rotate the least recently used valid recordings.
    if len(chosen) < len(SLOTS):
        available = {}
        for report in past:
            for _, level, clip in archived(report, folder):
                available[clip["audioFile"]] = report["date"], level, clip
        for _, level, clip in sorted(available.values(), key=lambda row: row[0]):
            key = next((k for k, value in SLOTS.items() if value == level and k not in chosen), None)
            if key:
                accept(key, clip)
            if len(chosen) == len(SLOTS):
                break
    if chosen.keys() != SLOTS.keys():
        raise ValueError(f"Missing qualified recordings for {sorted(SLOTS.keys() - chosen.keys())}")
    return chosen


def generate(root, now):
    today = now.date()
    day = (today - daily.START).days % daily.DAYS + 1
    phase = daily.study_phase(day)
    target = root / f"{today}.json"
    folder = media.OUTPUT if root.resolve() == daily.ROOT.resolve() else root / "english-media"
    existing = json.loads(target.read_text()) if target.exists() else None
    if existing:
        try:
            save_replay(existing, folder)
            return target
        except ValueError:
            pass  # Repair incomplete days, retaining qualifying entries in their original slots.

    past = daily.previous_lessons(root, today)
    with daily.client() as http:
        selected = select(http, day, past, existing, folder)
    original = entries(existing or {})
    tiers = {}
    for tier in daily.TIERS:
        clip = selected[tier]
        if original.get(tier, {}).get("listening", {}).get("url") == clip["url"]:
            tiers[tier] = {**original[tier], "level": SLOTS[tier], "listening": clip}
            continue
        known = {word["term"] for r in past for word in r["levels"][tier]["vocabulary"]}
        source = {"transcript": " ".join(clip["transcript"])}
        tiers[tier] = {
            "title": daily.bilingual(*phase), "level": SLOTS[tier], "minutes": 60,
            "listening": clip, "plan": daily.plan(tier, day),
            "vocabulary": daily.vocabulary(source, None, tier, known, day),
        }
        if assessment := daily.checkpoint(day):
            tiers[tier]["checkpoint"] = assessment
    result = {
        "date": today.isoformat(), "day": day, "updatedAt": now.isoformat(timespec="seconds"),
        "levels": tiers,
        "listeningExtras": [{"level": SLOTS["extra-0"], "listening": selected["extra-0"]}],
    }
    save_replay(result, folder)
    daily.write_lesson(target, result, replace=True)
    print(f"{today}: prepared four recordings with transcripts (A2, A2, B1, B1)")
    return target
