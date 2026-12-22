"""Independent enumeration of labeled histories, including the two passive observations."""

from collections import Counter, defaultdict
import csv
from fractions import Fraction as F
from itertools import combinations
from pathlib import Path
from unittest import TestCase, main

from benchmark_set_privacy import report_models
from passive_privacy import POLICIES, Scores, scores, table


def exhaustive(n, m, c, policy):
    # All admissible labeled histories have equal weight within a policy.
    people = range(n)
    by_payer = defaultdict(Counter)
    by_recipient = defaultdict(Counter)
    for payer in range(c, n):
        selections = [s for s in combinations(people, m) if payer in s]
        for s in selections:
            for r in s:
                if r == payer:
                    continue
                for t in [s] if policy == "pin" else selections:
                    for r2 in t if policy == "replace" else [r]:
                        if r2 == payer or r2 not in t:
                            continue
                        obs = (s, t, r if r < c else None, r2 if r2 < c else None)
                        by_payer[obs][payer] += 1
                        by_recipient[obs][r] += 1
    total = sum(sum(v.values()) for v in by_payer.values())

    def best(views):
        return F(sum(max(w.values()) for w in views.values()), total)

    exposed = sum(sum(v.values()) for k, v in by_payer.items() if k[2] is not None)
    unique = sum(sum(v.values()) for v in by_payer.values() if len(v) == 1)
    return Scores(best(by_payer), best(by_recipient), F(exposed, total), F(unique, total)), total


class TestPassive(TestCase):
    def test_all_small_histories(self):
        histories = 0
        for n in range(2, 8):
            for m in range(2, n + 1):
                for c in range(n):
                    for policy in POLICIES:
                        reference, count = exhaustive(n, m, c, policy)
                        self.assertEqual(scores(n, m, c, policy), reference, (n, m, c, policy))
                        histories += count
        for c in range(8):
            for policy in POLICIES:
                reference, count = exhaustive(8, 4, c, policy)
                self.assertEqual(scores(8, 4, c, policy), reference, (8, 4, c, policy))
                histories += count
        self.assertEqual(histories, 812313)

    def test_recorded_table(self):
        path = Path(__file__).resolve().parents[1] / "benchmarks/set-privacy/passive.csv"
        with path.open(newline="") as source:
            saved = list(csv.DictReader(source))
        self.assertEqual(len(saved), 390)
        self.assertEqual(saved, [{k: str(v) for k, v in row.items()} for row in table()])

    def test_original_model(self):
        baseline = {(x["registry"], x["width"], x["policy"]): x for x in report_models()}
        for x in table():
            if x["passive"] == 0:
                p = x["policy"]
                b = baseline[x["registry"], x["width"], "repeat" if p == "pin" else p]
                for k in ("payer_guess", "recipient_guess"):
                    self.assertEqual(b[k], x[k])

    def test_boundary(self):
        for p in POLICIES:
            s = scores(256, 128, 255, p)
            self.assertEqual(s, Scores(1, 1, 1, 1))
            self.assertIsNone(s.hidden)
            with self.assertRaises(ValueError):
                scores(8, 4, 8, p)
        self.assertEqual(scores(8, 8, 2, "pin").payer, F(1, 6))


if __name__ == "__main__":
    main()
