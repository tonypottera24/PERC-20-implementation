"""Check the recorded local runs against the public handle rule."""

from collections import defaultdict
from itertools import product
import csv
from pathlib import Path
from unittest import TestCase, main

from benchmark_relay import PublicQueue, SIZES

HERE = Path(__file__).resolve().parents[1] / "benchmarks/relay"


def read(name):
    with (HERE / name).open(newline="") as source:
        return list(csv.DictReader(source))


class RelayChecks(TestCase):
    def test_names_and_retries(self):
        # Withholding, an unknown handle and an earlier issue never spend a label.
        for t, u in ((0, 1), (99, 4)):
            queue = PublicQueue({73: t, 54: t, 35: u})
            self.assertEqual(
                [queue.deliver(i) for i in (3, 54, 54, 73, 35, 3, 35)],
                [False, True, False, False, True, False, False],
            )

    def test_family(self):
        keys = read("family.csv")
        self.assertEqual([int(row["width"]) for row in keys], list(SIZES))
        self.assertEqual(len({row["vk_hash"] for row in keys}), len(SIZES))
        for row in keys:
            self.assertEqual(int(row["public_words"]), 3 + 18 * int(row["width"]))

    def test_all_orders(self):
        runs = defaultdict(list)
        labels = {}
        for r in read("deliveries.csv"):
            runs[r["first"], int(r["a"]), int(r["b"])].append(r)
            self.assertEqual(labels.setdefault(r["handle"], r["label"]), r["label"])
        self.assertEqual(len(labels), 12)
        self.assertEqual(len(set(labels.values())), 2)
        self.assertEqual(set(runs), set(product(("first", "pending"), SIZES, SIZES)))
        for (role, a, b), rows in runs.items():
            other = "pending" if role == "first" else "first"
            self.assertEqual([int(r["index"]) for r in rows], [0, 1, 2, 3])
            self.assertEqual([int(r["width"]) for r in rows], [a, b, b, a])
            self.assertEqual(
                [r["handle"] for r in rows], [f"{role}-{a}", f"{role}-{b}", f"{other}-{b}", f"{role}-{a}"]
            )
            # Replace all descriptive fixture names by arbitrary handles.
            rename = {h: 31 + 13 * i for i, h in enumerate(sorted(labels))}
            queue = PublicQueue({rename[h]: 100 - int(t) for h, t in labels.items()})
            bits = [int(queue.deliver(rename[r["handle"]])) for r in rows]
            self.assertEqual(bits, [1, 0, 1, 0])
            for field in ("observed", "predicted"):
                self.assertEqual([int(r[field]) for r in rows], bits)
            self.assertEqual(rows[0]["root"], rows[1]["root"])
            self.assertEqual(rows[2]["root"], rows[3]["root"])
            self.assertEqual(rows[-1]["root"], runs[other, b, a][-1]["root"])


if __name__ == "__main__":
    main()
