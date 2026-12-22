"""Check the recorded local runs against the public handle rule."""

from collections import defaultdict
from itertools import permutations, product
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


    def test_disclosed_slots(self):
        actual = [
            (r["packet"], int(r["width"]), int(r["label"]), int(r["account"]), int(r["credit"]))
            for r in read("disclosures.csv")
        ]
        expected = []
        for packet in ("pay", "change", "cancel", "wide", "other"):
            width = 8 if packet in ("wide", "other") else 4
            for i in (3, 4, 6, 7) if width == 8 else (3, 4):
                credit = {("pay", 3): 30, ("other", 6): 10}.get((packet, i), 0)
                expected.append((packet, width, int(packet == "other"), i, credit))
        self.assertCountEqual(actual, expected)

    def test_session_orders(self):
        runs = defaultdict(list)
        for r in read("session.csv"):
            runs[r["policy"], tuple(r["order"].split())].append(r)
        expected = {
            (policy, order)
            for policy, alt in (("pinned", "change"), ("unrestricted", "wide"))
            for order in permutations(("pay", alt, "cancel", "other"))
        }
        self.assertEqual(set(runs), expected)
        # All drafts reference genesis. The first call by each payer wins.
        # A fixed set of winning packets gives one live root in either order.
        roots = {}
        for (_, order), rows in runs.items():
            self.assertEqual([int(r["index"]) for r in rows], list(range(5)))
            self.assertEqual([r["packet"] for r in rows], [*order, order[0]])
            winners = {}
            for row in rows:
                name = row["packet"]
                payer = 2 if name == "other" else 1
                self.assertEqual(int(row["label"]), payer - 1)
                ok = int(payer not in winners)
                for field in ("ideal", "predicted", "observed"):
                    self.assertEqual(int(row[field]), ok)
                winners.setdefault(payer, name)
                accepted = frozenset(winners.values())
                passive = 400 + 30 * ("pay" in accepted) + 10 * ("other" in accepted)
                self.assertEqual(int(row["passive_balance"]), passive)
                self.assertEqual(roots.setdefault(accepted, row["root"]), row["root"])
            self.assertEqual(set(winners), {1, 2})
        self.assertEqual(len(roots), 9)
        self.assertEqual(len(set(roots.values())), len(roots))


if __name__ == "__main__":
    main()
