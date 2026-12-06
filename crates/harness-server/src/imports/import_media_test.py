"""Tests for import_media.py (run with: python -I import_media_test.py)."""
import importlib.util
import json
import os
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("import_media", os.path.join(HERE, "import_media.py"))
im = importlib.util.module_from_spec(spec)
spec.loader.exec_module(im)


class Plan(unittest.TestCase):
    def test_frames_are_capped_and_inside(self):
        ts = im.plan_frames(3600, 12)
        self.assertEqual(len(ts), 12)
        self.assertTrue(all(0 < t < 3600 for t in ts))
        self.assertEqual(im.plan_frames(0), [0.0])
        self.assertEqual(len(im.plan_frames(5, 12)), 1)

    def test_audio_is_capped(self):
        self.assertEqual(im.clip_audio(5000, 600), 600)
        self.assertEqual(im.clip_audio(42, 600), 42)
        self.assertEqual(im.clip_audio(0, 600), 600)

    def test_runs_without_tools_and_prints_only_json(self):
        env = dict(os.environ, PATH="")
        out = subprocess.run([sys.executable, "-I", os.path.join(HERE, "import_media.py")],
                             input=json.dumps({"urls": ["https://example.com/v"], "files": []}),
                             capture_output=True, text=True, env=env, timeout=60)
        v = json.loads(out.stdout)
        self.assertEqual(v["ocr"], [])
        self.assertTrue(any("yt-dlp" in n for n in v["notes"]))


if __name__ == "__main__":
    unittest.main()
