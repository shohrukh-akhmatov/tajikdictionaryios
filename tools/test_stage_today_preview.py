"""Synthetic host-only coverage; not Xcode, codesign or runtime evidence."""
import hashlib
from pathlib import Path
import subprocess
import tempfile
import unittest


class PreviewTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        app = root / "Example App.app"
        app.mkdir()
        self.src = root / "today_a2.v1.json"
        self.src.write_bytes(b'{"test":"synthetic"}')
        self.out = app / self.src.name
        self.env = dict(TARGET_BUILD_DIR=str(root), UNLOCALIZED_RESOURCES_FOLDER_PATH=app.name,
                        CONFIGURATION="Debug", ACTION="build",
                        SCRIPT_OUTPUT_FILE_0=str(self.out), SCRIPT_INPUT_FILE_1=str(self.src),
                        ZABONO_TODAY_SHA256=hashlib.sha256(self.src.read_bytes()).hexdigest(),
                        ZABONO_PRIVATE_TODAY="YES")

    def run_stage(self, success=True, **env):
        result = subprocess.run(["/bin/sh", str(Path(__file__).with_name("stage_today_preview.sh"))],
                                env={**self.env, **env}, capture_output=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)

    def test_opt_in_then_opt_out(self):
        self.run_stage()
        self.assertEqual(self.out.read_bytes(), self.src.read_bytes())
        self.src.unlink()
        self.run_stage(ZABONO_PRIVATE_TODAY="NO")
        self.assertFalse(self.out.exists())

    def test_release_archive_and_unrecognized_config(self):
        for change in (dict(CONFIGURATION="Release"), dict(CONFIGURATION="Other"),
                       dict(ACTION="install")):
            with self.subTest(change=change):
                self.out.write_bytes(b"stale")
                self.run_stage(**change)
                self.assertFalse(self.out.exists())

    def test_bad_or_missing_input(self):
        self.run_stage(False, ZABONO_TODAY_SHA256="0" * 64)
        self.assertFalse(self.out.exists())
        self.src.unlink()
        self.run_stage(False)
        self.assertFalse(self.out.exists())

    def test_outside_declared_output_is_untouched(self):
        self.run_stage(False, SCRIPT_OUTPUT_FILE_0=str(self.src))
        self.assertEqual(self.src.read_bytes(), b'{"test":"synthetic"}')


if __name__ == "__main__":
    unittest.main()
