"""The release image needs both icon positions even when Finder is unavailable."""

import shlex
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
APP_NAME = next(shlex.split(line.partition("=")[2])[0]
                for line in (ROOT / "identity.env").read_text().splitlines()
                if line.startswith("APP_NAME="))


class DMGLayout(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.target = Path(tmp.name) / ".DS_Store"
        self.tool = shutil.copytree(ROOT / "tools/dmg-layout", Path(tmp.name) / "layout")

    def prepare(self, name=APP_NAME):
        # A regular build must work without the maintainer's generator dependencies.
        return subprocess.run([sys.executable, "-I", "-S", str(self.tool / "layout.py"),
                               name, str(self.target)], capture_output=True, text=True, timeout=10)

    def test_opens_in_icon_view(self):
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        # The root folder needs an explicit view, even when Finder defaults to a list.
        record = struct.pack(">I", 1) + ".".encode("utf-16be") + b"icvltypeicnv"
        self.assertEqual(self.target.read_bytes().count(record), 1, "Missing or duplicate icon view record")

    def test_positions_for_both_items(self):
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        data = self.target.read_bytes()
        for item, x in [(APP_NAME + ".app", 130), ("Applications", 350)]:
            # Finder records the filename, then an Iloc blob with length, x and y.
            self.assertIn(item.encode("utf-16be") + b"Ilocblob" + struct.pack(">III", 16, x, 150), data)

    def test_rejects_layout_for_another_app(self):
        result = self.prepare(APP_NAME + " Renamed")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CONTRIBUTING.md", result.stderr)
        self.assertFalse(self.target.exists())

    def test_rejects_damaged_template(self):
        template = self.tool / "layout.dsstore"
        template.write_bytes(template.read_bytes()[:64])
        result = self.prepare()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CONTRIBUTING.md", result.stderr)
        self.assertFalse(self.target.exists())

    def test_missing_template_explains_how_to_recover(self):
        (self.tool / "layout.dsstore").unlink()
        result = self.prepare()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CONTRIBUTING.md", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertFalse(self.target.exists())
