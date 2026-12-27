"""Run in the offline guest after make build."""
import subprocess
import sys
import unittest

EXE = "build/Vein.app/Contents/MacOS/Vein"


class WorkloadTests(unittest.TestCase):
    def test_stalled_page_names_step_and_fails(self):
        result = subprocess.run(
            [sys.executable, "-B", "tests/journeys/workload.py", EXE, "--stall"],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FAILED: open tab 1 (timed out)", result.stdout)
        self.assertNotIn("Median", result.stdout)

    def test_switch_statistics(self):
        from workload import switches
        self.assertEqual(switches(list(range(100, 0, -1))), (50.5, 95))
        with self.assertRaises(ValueError):
            switches([1] * 99)


if __name__ == "__main__":
    unittest.main()
