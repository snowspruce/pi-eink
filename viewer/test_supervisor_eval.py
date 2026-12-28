"""Golden-case eval runner sanity: 15 deterministic cases must all pass."""
import json
import pathlib
import subprocess
import sys
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


class SupervisorEvalTests(unittest.TestCase):
    def test_eval_runner_passes_and_matches_baseline(self):
        proc = subprocess.run(  # noqa: S603 - local script, fixed argv
            [sys.executable, str(ROOT / "scripts" / "eval_supervisor.py"), "--json"],
            capture_output=True, text=True, timeout=20,
        )
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        payload = json.loads(proc.stdout)
        self.assertEqual((payload["total"], payload["passed"]), (15, 15))
        baseline = json.loads((ROOT / "scripts" / "eval" / "supervisor" / "baseline.json")
                              .read_text(encoding="utf-8"))
        self.assertEqual((baseline["total"], baseline["passed"]), (15, 15))


if __name__ == "__main__":
    unittest.main()
