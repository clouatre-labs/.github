"""Tests for the scoring in tools/template-bench/bench.py; no model calls."""

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools" / "template-bench"))

import bench


def rows(**errors):
    return [{"case": "c", "grader": g, "arm": arm, "n": n, "missed": count, "wrong": 0, "scope": 0}
            for arm, count in errors.items() for n in (1, 2, 3) for g in (1, 2)]


class TemplateBenchTest(unittest.TestCase):
    def test_rule_passes_when_candidate_ties_baseline_and_beats_none(self):
        self.assertTrue(bench.passes(bench.means(rows(none=2, baseline=1, candidate=1))))

    def test_rule_fails_when_candidate_only_ties_none(self):
        self.assertFalse(bench.passes(bench.means(rows(none=1, baseline=1, candidate=1))))

    def test_p_value_is_one_without_a_difference_and_low_with_a_clear_one(self):
        data = rows(none=9, baseline=1, candidate=1)
        self.assertEqual(bench.p_value(data, "candidate", "baseline", draws=200), 1)
        self.assertLess(bench.p_value(data, "candidate", "none", draws=2000), 0.15)

    def test_blind_hides_arms_and_differs_between_graders(self):
        runs = [{"arm": a, "n": n} for a in bench.ISSUE_ARMS for n in (1, 2, 3)]
        first, second = bench.blind(runs, "c1"), bench.blind(runs, "c2")
        self.assertEqual(set(first), {f"P{i}" for i in range(1, 10)})
        self.assertNotEqual(list(first.values()), list(second.values()))

    def test_marker_survives_json_escaping(self):
        self.assertIn(bench.squash("Say what you did not test."),
                      bench.squash(r"results. Say what you did\nnot test. \u003e"))

    def test_last_comment_spans_lines(self):
        self.assertEqual(bench.last_comment("<!-- a -->\n<!-- Say what\nyou ran. -->\n"), "saywhatyouran")


if __name__ == "__main__":
    unittest.main()
