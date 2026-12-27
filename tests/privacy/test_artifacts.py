import subprocess
import sys
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

from check_artifacts import check_artifacts, check_launch


class ArtifactTest(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.folder = Path(root.name) / "test-folder"
        self.folder.mkdir()

    def scan(self, expected, *paths):
        result = subprocess.run([
            sys.executable, "tests/privacy/check_artifacts.py",
            "--marker", "VeinPrivate27", "--marker", "VeinClear27", *paths
        ], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, expected + "\n" if expected else "")
        self.assertEqual(result.returncode, int(bool(expected)))

    def test_scans_each_file_and_nested_directory(self):
        log = self.folder / "console.log"
        log.write_text("ordinary diagnostic")
        evidence = self.folder / "reports"
        evidence.mkdir()
        report = evidence / "Vein.ips"
        report.write_text("synthetic crash output")
        self.scan("", log, evidence)
        report.write_text("synthetic VeinClear27")
        self.scan("Synthetic browsing data found in an artifact.", log, evidence)
        report.unlink()
        log.write_text("VeinPrivate27")
        self.scan("Synthetic browsing data found in an artifact.", self.folder)

    def test_binary_recovery_record_at_buffer_boundary(self):
        for encoding in ("utf-8", "utf-16-be", "utf-16-le"):
            with self.subTest(encoding=encoding):
                (self.folder / "recovery.plist").write_bytes(
                    b"\x00" * 65533 + "veinPRIVATE27".encode(encoding))
                self.scan("Synthetic browsing data found in an artifact.", self.folder)

    def test_no_false_pass_for_missing_inputs_or_links(self):
        self.scan("No files to check in a requested directory.", self.folder)
        self.scan("Could not read all requested artifacts.", self.folder / "missing")
        (self.folder / "link").symlink_to(self.folder)
        self.scan("Cannot check links or special files.", self.folder)

    def test_marker_in_filename(self):
        (self.folder / "VeinPrivate27.log").touch()
        self.scan("Synthetic browsing data found in an artifact name.", self.folder)

    def test_captured_output_does_not_echo_the_match(self):
        for output in ((b"VeinPrivate27", b""), (b"", b"VeinPrivate27")):
            with self.assertRaisesRegex(SystemExit, "^Synthetic browsing data found in process output[.]$"):
                check_artifacts(["VeinPrivate27"], [], *output)

    def test_aborted_clear_reports_the_failure_without_printing_raw_output(self):
        (self.folder / "profile").write_text("VeinClear27")
        result = subprocess.CompletedProcess([], 1, b"", b"sensitive\nClear data timed out on line 12\n")
        with self.assertRaisesRegex(SystemExit, r"^Clear failed \(Clear data timed out on line 12\)$"):
            check_launch(result, self.folder, ["VeinClear27"], "Clear", clearing=True)
        result.stderr = b"VeinClear27"
        with self.assertRaisesRegex(SystemExit, "found in process output"):
            check_launch(result, self.folder, ["VeinClear27"], "Clear", clearing=True)

    def test_clear_only_reports_known_residual_categories(self):
        result = subprocess.CompletedProcess([], 1, b"", b"Residual category private path\n"
                                             b"Residual category Cached images and files\n"
                                             b"Vein test failed (exit 1)\n")
        with self.assertRaises(SystemExit) as error:
            check_launch(result, self.folder, ["VeinClear27"], "Clear", clearing=True)
        self.assertEqual(str(error.exception), "Clear failed (Residual category Cached images and files)")

    def test_failed_private_launch_still_checks_disk(self):
        profile = self.folder / "profile"
        profile.write_text("VeinPrivate27")
        result = subprocess.CompletedProcess([], 1, b"", b"Private assertion 17")
        with self.assertRaisesRegex(SystemExit, "found in an artifact"):
            check_launch(result, self.folder, ["VeinPrivate27"], "Private", interrupted=True)
        profile.write_text("normal")
        with patch("check_artifacts.app_dirs", return_value=[]):
            with self.assertRaisesRegex(SystemExit, r"^Private failed \(Private assertion 17\)$"):
                check_launch(result, self.folder, ["VeinPrivate27"], "Private", interrupted=True)

    def test_empty_home_does_not_hide_a_launcher_failure(self):
        for reason in ("Vein test failed (exit -11)", "No Vein window after launch",
                       "Test preferences domain already exists"):
            result = subprocess.CompletedProcess([], 1, b"", f"private path\n{reason}\n".encode())
            with patch("check_artifacts.app_dirs", return_value=[]), self.assertRaises(SystemExit) as error:
                check_launch(result, self.folder, ["VeinPrivate27"], "Private", interrupted=True)
            self.assertEqual(str(error.exception), f"Private failed ({reason})")

    def test_only_the_current_cache_and_temp_directories_are_checked(self):
        (self.folder / "profile").write_text("normal")
        result = subprocess.CompletedProcess([], 1, b"", b"Vein test failed (exit -9)")
        domain = "org.gordysc.vein.test." + str(uuid.uuid5(uuid.NAMESPACE_URL, str(self.folder.resolve())))
        roots = [self.folder.parent / name for name in ("cache", "temporary")]
        for root in roots:
            root.mkdir()
            (root / "another-app").write_text("VeinPrivate27")
            (root / "com.apple.WebKit.Networking+another-app").write_text("VeinPrivate27")

        def verify():
            with patch("subprocess.check_output", side_effect=list(map(str, roots))):
                check_launch(result, self.folder, ["VeinPrivate27"], "Private", interrupted=True)

        verify()
        for root in roots:
            for prefix in ("", "com.apple.WebKit.Networking+", "com.apple.WebKit.WebContent+",
                           "com.apple.WebKit.GPU+"):
                folder = root / (prefix + domain)
                folder.mkdir()
                log = folder / "trace"
                log.write_text("VeinPrivate27")
                with self.assertRaisesRegex(SystemExit, "found in an artifact"):
                    verify()
                log.unlink()
        verify()


if __name__ == "__main__":
    unittest.main()
