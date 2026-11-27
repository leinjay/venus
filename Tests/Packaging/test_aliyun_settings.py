import csv
import importlib.util
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/prepare_aliyun_models.py"
spec = importlib.util.spec_from_file_location("prepare_aliyun_models", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class AliyunSettingsTests(unittest.TestCase):
    def test_csv_key_value_format_and_private_bundle_output(self):
        with tempfile.TemporaryDirectory() as folder:
            source, output = Path(folder) / "keys.csv", Path(folder) / "settings.plist"
            with source.open("w", encoding="utf-8-sig", newline="") as stream:
                csv.writer(stream).writerows([
                    ("apiKey", "sk-test-private"),
                    ("openAiCompatible", "https://ws-test.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/"),
                    ("description", "description,with comma")])
            env = {k: v for k, v in os.environ.items() if not k.startswith("ALIYUN_")}
            result = subprocess.run([sys.executable, str(SCRIPT), "--csv", str(source), "--output", str(output)],
                                    capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("sk-test-private", result.stdout + result.stderr)
            self.assertEqual(plistlib.loads(output.read_bytes()), {
                "apiKey": "sk-test-private",
                "baseURL": "https://ws-test.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"})
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)

    def test_rejects_wrong_destinations_and_header_injection(self):
        for address in ["http://dashscope.aliyuncs.com/compatible-mode/v1",
                        "https://example.com/compatible-mode/v1",
                        "https://dashscope.aliyuncs.com.evil.com/compatible-mode/v1",
                        "https://user:pass@dashscope.aliyuncs.com/compatible-mode/v1",
                        "https://dashscope.aliyuncs.com/compatible-mode/v1?key=secret",
                        "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions"]:
            with self.subTest(address=address), self.assertRaises(ValueError):
                module.validate({"apiKey": "test-key", "baseURL": address})
        with self.assertRaises(ValueError):
            module.validate({"apiKey": "bad\nheader", "baseURL": "https://dashscope.aliyuncs.com/compatible-mode/v1"})

    def test_explicit_missing_csv_does_not_silently_reuse_old_key(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "settings.plist"
            output.write_bytes(plistlib.dumps({"apiKey": "old-key", "baseURL": "https://dashscope.aliyuncs.com/compatible-mode/v1"}))
            old = output.read_bytes()
            env = {k: v for k, v in os.environ.items() if not k.startswith("ALIYUN_")}
            env["ALIYUN_ALLOW_MISSING"] = "1"
            result = subprocess.run([sys.executable, str(SCRIPT), "--csv", str(Path(folder) / "missing.csv"), "--output", str(output)],
                                    capture_output=True, text=True, env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(output.read_bytes(), old)

    def test_cloud_build_without_credentials_keeps_optional_resource_for_xcode(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            output = folder / "settings.plist"
            args = [str(SCRIPT), "--output", str(output)]
            with mock.patch.object(module, "ROOT", folder / "checkout"), mock.patch.object(Path, "home", return_value=folder), \
                    mock.patch.object(sys, "argv", args), mock.patch.dict(os.environ, {"ALIYUN_ALLOW_MISSING": "1"}, clear=True):
                module.main()
                initial = output.read_bytes()
                module.main()
                self.assertEqual(output.read_bytes(), initial)
                self.assertEqual(plistlib.loads(initial), {"apiKey": "", "baseURL": module.DEFAULT_BASE_URL})
                with mock.patch.dict(os.environ, {}, clear=True), self.assertRaises(ValueError):
                    module.main()


if __name__ == "__main__":
    unittest.main()
