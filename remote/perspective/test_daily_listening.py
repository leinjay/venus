import hashlib
import json
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

import daily_listening as policy

daily = policy.daily


def clip(i):
    return {
        "title": {"en": f"Lesson {i}"}, "url": f"https://www.elllo.org/english/1501/{i}-Lesson.htm",
        "audioUrl": f"https://www.elllo.org/Audio/{i}.mp3",
        "audioFile": hashlib.sha256(str(i).encode()).hexdigest() + ".mp3",
        "transcript": [f"Speaker {i} has a story to tell today. " * 10],
    }


class DailyListeningTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.folder = self.root / "english-media"
        self.folder.mkdir()
        self.now = datetime(2026, 12, 27, 7, tzinfo=daily.BEIJING)
        self.clips = {key: clip(i) for i, key in enumerate(policy.SLOTS)}
        for item in self.clips.values():
            (self.folder / item["audioFile"]).touch()

    def test_reject_empty_short_embed_and_corrupt(self):
        item = clip(0)
        for transcript in (None, [], ["  "], ["Listen now"], ["没有英文原文" * 50]):
            self.assertIsNone(policy.recording({**item, "transcript": transcript}))
        self.assertIsNone(policy.recording({**item, "audioUrl": "", "audioEmbedUrl": "https://example.org"}))
        self.assertFalse(policy.playable(self.folder, item["audioFile"]))

    @patch.object(policy, "playable", return_value=True)
    def test_daily_mix_repeat_run_and_offline_rollover(self, _):
        with patch.object(policy, "select", return_value=self.clips) as select:
            path = daily.generate(self.root, self.now)
            before = path.read_bytes()
            daily.generate(self.root, self.now)
            self.assertEqual(select.call_count, 1)
            self.assertEqual(path.read_bytes(), before)
        with patch.object(daily, "live_urls", return_value=[]):
            after = daily.generate(self.root, self.now + timedelta(days=10))
        result = json.loads(after.read_bytes())
        self.assertEqual(result["day"], 1)
        self.assertEqual(sorted(i["level"] for i in policy.entries(result).values()), ["A2", "A2", "B1", "B1"])
        self.assertEqual(len(policy.replay(result, self.folder)), 4)
        extra = result["listeningExtras"][0]
        extra["listening"] = result["levels"]["support"]["listening"]
        with self.assertRaises(ValueError):
            policy.replay(result, self.folder)
        extra["level"] = "B2"
        with self.assertRaises(ValueError):
            policy.replay(result, self.folder)

    def test_incomplete_batch_never_publishes(self):
        with patch.object(daily, "live_urls", return_value=[]), self.assertRaises(ValueError):
            daily.generate(self.root, self.now)
        self.assertFalse(list(self.root.rglob("*.json")))

    @patch.object(policy, "playable", return_value=True)
    def test_skip_failed_download_and_embed(self, _):
        def index(http, level, **options):
            if options:
                return []
            return [(f"https://www.elllo.org/english/1501/{level}-{i}.htm", "") for i in range(4)]

        def source(http, url):
            return {"url": url, "title": url, "american": False, "paragraphs": [url * 20],
                    "transcript": url * 20, "players": {} if "-0." in url else {"audioUrl": url + ".mp3"}}

        def download(http, url, ext, folder):
            if "-1." in url:
                raise ValueError("bad audio")
            return hashlib.sha256(url.encode()).hexdigest() + ".mp3"

        with patch.object(daily, "live_urls", side_effect=index), patch.object(daily, "listening_source", side_effect=source), \
             patch.object(policy.media, "download", side_effect=download):
            items = policy.select(None, 1, [], None, self.folder)
        self.assertEqual(len(items), 4)
        for key, item in items.items():
            self.assertIn(policy.SLOTS[key], item["url"])
            self.assertRegex(item["url"], r"-[23]\.htm$")


if __name__ == "__main__":
    unittest.main()
