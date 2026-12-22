"""Cross-check the set-only model by counting all labeled small-registry histories."""

from collections import Counter, defaultdict
from fractions import Fraction
from itertools import combinations, product
from unittest import TestCase, main

from benchmark_set_privacy import N, M, distribution, pinned_model, report_models, skewed_single


def enumerate_views(policy):
    # Index by the two public lists. Count labeled histories for each role
    # before taking the most likely account per observation.
    payer_counts, recipient_counts = defaultdict(Counter), defaultdict(Counter)
    for payer in range(N):
        selections = [s for s in combinations(range(N), M) if payer in s]
        for first, second in product(selections, repeat=2):
            if policy == "pin" and first != second:
                continue
            for r, t in product(first, second):
                if payer in (r, t) or (policy == "redraw" and r != t):
                    continue
                payer_counts[first, second][payer] += 1
                recipient_counts[first, second][r] += 1
    total = sum(sum(c.values()) for c in payer_counts.values())
    common = Counter()
    for (s, t), counts in payer_counts.items():
        common[len(set(s) & set(t))] += sum(counts.values())

    def score(table):
        return Fraction(sum(max(c.values()) for c in table.values()), total)

    return {k: Fraction(v, total) for k, v in common.items()}, score(payer_counts), score(recipient_counts)


class TestPrivacy(TestCase):
    def test_both_roles(self):
        for policy, shared in (("redraw", 2), ("replace", 1)):
            dist, payer, recipient = enumerate_views(policy)
            self.assertEqual(dist, distribution(N, M, shared))
            modeled = next(
                r for r in report_models() if r["registry"] == N and r["width"] == M and r["policy"] == policy
            )
            self.assertEqual(float(payer), modeled["payer_guess"])
            self.assertEqual(float(recipient), modeled["recipient_guess"])

    def test_pinned(self):
        dist, payer, recipient = enumerate_views("pin")
        self.assertEqual(dist, {M: 1})
        self.assertEqual((payer, recipient), (Fraction(1, M), Fraction(1, M)))
        for row in pinned_model():
            n, m = row["registry"], row["width"]
            payees = set(range(1, m))
            self.assertEqual(row["target_fraction"], sum(i in payees for i in range(1, n)) / (n - 1))
            self.assertEqual(row["other_target_fraction"], sum(i in payees for i in range(2, n)) / (n - 2))
            self.assertAlmostEqual(row["target_fraction"] + row["wait_fraction"], 1)

    def test_first_packet(self):
        # The two high-activity accounts each issue nine times as often as
        # one of the other six accounts.
        for m in range(2, N + 1):
            counts = defaultdict(Counter)
            for payer in range(N):
                for s in combinations(range(N), m):
                    if payer in s:
                        counts[s][payer] += 9 if payer < 2 else 1
            direct = Fraction(
                sum(max(v.values()) for v in counts.values()), sum(sum(v.values()) for v in counts.values())
            )
            self.assertEqual(skewed_single(N, m), direct)

    def test_boundaries(self):
        self.assertEqual(distribution(256, 4, 1)[1], Fraction(252 * 251 * 250, 255 * 254 * 253))
        for shared in (1, 2):
            self.assertEqual(distribution(N, N, shared), {N: 1})
        for row in report_models():
            self.assertLessEqual(1 / row["width"], row["payer_guess"])
            self.assertLessEqual(row["payer_guess"], 1)
            if row["policy"] != "replace":
                self.assertEqual(row["singleton"], 0)


if __name__ == "__main__":
    main()
