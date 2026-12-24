from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class AliyunSettingsTests(unittest.TestCase):
    def test_xcode_does_not_generate_or_copy_private_settings(self):
        project = (ROOT / "VenusTools.xcodeproj/project.pbxproj").read_text()
        for token in ("AliyunCredentials.plist", "aliyun-apikey.csv", "prepare_aliyun_models.py", "ALIYUN_API_KEY"):
            with self.subTest(token=token):
                self.assertNotIn(token, project)

    def test_ci_does_not_provision_aliyun_keys(self):
        workflow = (ROOT / ".github/workflows/build.yml").read_text()
        self.assertNotIn("ALIYUN_API_KEY", workflow)
        self.assertNotIn("prepare_aliyun_models.py", workflow)


if __name__ == "__main__":
    unittest.main()
