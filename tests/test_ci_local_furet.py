"""Tests for the furet check in scripts/ci-local.sh, run with the furet pinned in tools.lock."""

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "ci-local.sh"
RULE = "wf/missing-permission"
CLEAN = "on: push\npermissions: {}\njobs: {}\n"
FAILING = "on: push\njobs:\n  a:\n    runs-on: x\n    steps:\n      - run: gh pr comment 1 --body hi\n"


class FuretCheckTest(unittest.TestCase):
    def run_check(self, workflow: str, sarif: bool, sarif_out: str = "furet.sarif") -> tuple[int, str, list[str] | None]:
        """Run the check on a one-workflow repo; return (exit code, log, SARIF rule ids or None)."""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            subprocess.run(["git", "init", "-q", tmp], check=True)
            path = repo / ".github" / "workflows" / "a.yml"
            path.parent.mkdir(parents=True)
            path.write_text(workflow)
            env = {k: v for k, v in os.environ.items() if k != "FURET_SARIF_OUT"}
            if sarif:
                env["FURET_SARIF_OUT"] = sarif_out
            proc = subprocess.run(
                ["bash", str(SCRIPT), "--check", "furet"],
                cwd=repo, env=env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            )
            report = repo / "furet.sarif"
            rules = None
            if report.exists():
                rules = [r["ruleId"] for r in json.loads(report.read_text())["runs"][0]["results"]]
            return proc.returncode, proc.stdout, rules

    def test_clean_repo_passes(self):
        for sarif, expected in ((False, None), (True, [])):
            with self.subTest(sarif=sarif):
                code, log, rules = self.run_check(CLEAN, sarif)
                self.assertEqual(code, 0, log)
                self.assertIn("PASS furet", log)
                self.assertEqual(rules, expected)

    def test_finding_blocks_and_is_logged(self):
        for sarif, expected in ((False, None), (True, [RULE])):
            with self.subTest(sarif=sarif):
                code, log, rules = self.run_check(FAILING, sarif)
                self.assertEqual(code, 1, log)
                self.assertIn(RULE, log)
                self.assertEqual(rules, expected)

    def test_unwritable_sarif_blocks(self):
        code, log, _ = self.run_check(CLEAN, True, "missing/furet.sarif")
        self.assertEqual(code, 1, log)
        self.assertIn("FAIL furet", log)


if __name__ == "__main__":
    unittest.main()
