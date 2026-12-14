"""Synthetic fixtures validate scoring logic only."""
import tempfile
import unittest
from pathlib import Path

from score import CASES, read, evaluate, tokens, distance, compare, contains


class TestScoring(unittest.TestCase):
    def setUp(self):
        self.cases = read(CASES)
        self.rows = {k: {"text": row["reference"]} for k, row in self.cases.items()}

    def test_reference(self):
        report, passed = evaluate(self.cases, self.rows)
        self.assertEqual(len(self.cases), 48)
        self.assertEqual(report["issues"], {})
        self.assertEqual(report["mer"], 0)
        self.assertIsNone(report["p95_ms"])
        self.assertTrue(all(passed.values()))
        self.assertNotIn("05", passed)

    def test_boundaries_and_case(self):
        self.assertFalse(contains("rust", "Rust"))
        self.assertFalse(contains("Golang", "Go"))
        self.assertTrue(contains("用Go试试", "Go"))
        self.assertEqual(tokens("请用Node.js 17"), ["请", "用", "node", "js", "17"])
        self.assertEqual(distance(tokens("我爱Swift"), tokens("我爱Rust")), 1)

    def test_paired_changes(self):
        self.rows["01"]["text"] = "跟星桥说一下。"
        r, a = evaluate(self.cases, self.rows)
        self.assertEqual(r["cases_with_intrusion"][0], 1)
        self.assertEqual(r["issues"]["01"]["lost"], ["不要"])
        self.rows["01"]["text"] = self.cases["01"]["reference"]
        self.rows["23"]["text"] = "猜出来的文字"
        r, b = evaluate(self.cases, self.rows)
        self.assertEqual(r["noise_with_output"], [1, 4])
        self.assertEqual(compare(a, b), {"fixed_checks": ["01"], "broken_checks": ["23"], "net": 0})

    def test_latency(self):
        for i in range(1, 21):
            self.rows[f"{i:02}"]["ms"] = 10*i
        self.rows["23"]["ms"] = 99000
        r, _ = evaluate(self.cases, self.rows)
        self.assertEqual((r["p50_ms"], r["p95_ms"]), (100, 190))

    def test_invalid(self):
        for bad in (-1, True, float("inf"), float("nan")):
            self.rows["02"]["ms"] = bad
            with self.assertRaises(ValueError):
                evaluate(self.cases, self.rows)
        del self.rows["02"]
        with self.assertRaises(ValueError):
            evaluate(self.cases, self.rows)

    def test_duplicate(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/"data.jsonl"
            path.write_text('{"id":"01"}\n'*2, encoding="utf-8")
            with self.assertRaises(ValueError):
                read(path)


if __name__ == "__main__":
    unittest.main()
