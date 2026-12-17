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

    def run_stage(self, success=True, script=None, **env):
        script = script or Path(__file__).with_name("stage_today_preview.sh")
        result = subprocess.run(["/bin/sh", str(script)],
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

    def lookup_paths(self):
        src = self.src.parent / "lu01_lookup.private.v1.json"
        src.write_bytes(b'{"lookup":"synthetic only"}')
        out = self.out.parent / src.name
        return src, out, dict(SCRIPT_INPUT_FILE_2=str(src), SCRIPT_OUTPUT_FILE_1=str(out),
                              ZABONO_PRIVATE_LOOKUP="YES")

    def test_disabled_lookup_removes_stale_without_disturbing_one_asset_preview(self):
        src, out, env = self.lookup_paths()
        out.write_bytes(b"stale")
        src.unlink()
        env["ZABONO_PRIVATE_LOOKUP"] = "NO"
        self.run_stage(**env)
        self.assertEqual(self.out.read_bytes(), self.src.read_bytes())
        self.assertFalse(out.exists())

    def test_both_outputs_removed_in_release_archive_and_default(self):
        _, out, env = self.lookup_paths()
        for change in (dict(CONFIGURATION="Release"), dict(ACTION="install"),
                       dict(ZABONO_PRIVATE_TODAY="NO", ZABONO_PRIVATE_LOOKUP="NO")):
            with self.subTest(change=change):
                self.out.write_bytes(b"stale")
                out.write_bytes(b"stale")
                self.run_stage(**{**env, **change})
                self.assertFalse(self.out.exists())
                self.assertFalse(out.exists())

    def test_wrong_digest_and_missing_lookup_roll_back_both(self):
        src, out, env = self.lookup_paths()
        for missing in (False, True):
            with self.subTest(missing=missing):
                if missing:
                    src.unlink()
                self.out.write_bytes(b"stale")
                out.write_bytes(b"stale")
                self.run_stage(False, **env)
                self.assertFalse(self.out.exists())
                self.assertFalse(out.exists())

    def test_lookup_requires_declared_output_and_opted_in_candidate(self):
        src, out, env = self.lookup_paths()
        self.run_stage(False, **{**env, "SCRIPT_OUTPUT_FILE_1": ""})
        self.assertFalse(self.out.exists())
        self.run_stage(False, **{**env, "ZABONO_PRIVATE_TODAY": "NO"})
        self.assertFalse(out.exists())
        self.run_stage(False, **{**env, "SCRIPT_OUTPUT_FILE_1": str(src)})
        self.assertEqual(src.read_bytes(), b'{"lookup":"synthetic only"}')

    def test_positive_lookup_with_test_only_substituted_pin(self):
        src, out, env = self.lookup_paths()
        source = Path(__file__).with_name("stage_today_preview.sh").read_text()
        approved = "eba9c82a971daa6e11e374e4513d60f3d21a2949253ac755e1b96b7f0b8dbd34"
        self.assertEqual(source.count(approved), 1)
        staged_script = self.src.parent / "test_only_stage.sh"
        staged_script.write_text(source.replace(approved, hashlib.sha256(src.read_bytes()).hexdigest()))
        self.run_stage(script=staged_script, **env)
        self.assertEqual(self.out.read_bytes(), self.src.read_bytes())
        self.assertEqual(out.read_bytes(), src.read_bytes())
        self.run_stage(**{**env, "ZABONO_PRIVATE_LOOKUP": "NO"})
        self.assertTrue(self.out.exists())
        self.assertFalse(out.exists())

    def test_stale_undeclared_lookup_refuses_to_report_clean_success(self):
        _, out, _ = self.lookup_paths()
        out.write_bytes(b"stale")
        self.run_stage(False)
        self.assertEqual(out.read_bytes(), b"stale")

    def test_output_as_input_is_never_deleted(self):
        _, out, env = self.lookup_paths()
        out.write_bytes(b"do not remove")
        self.run_stage(False, **{**env, "SCRIPT_INPUT_FILE_2": str(out)})
        self.assertEqual(out.read_bytes(), b"do not remove")


if __name__ == "__main__":
    unittest.main()
