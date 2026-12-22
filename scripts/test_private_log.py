"""Offline checks of the synthetic ledger, paired releases and measured traces."""

import csv
from itertools import permutations
from pathlib import Path
from unittest import TestCase, main

from log_wallet import Directory, Entry, LIMIT, Record, Wallet, commitment, digest

HERE = Path(__file__).resolve().parents[1] / "benchmarks/private-log"


def load(name):
    with (HERE / name).open(newline="") as src:
        return list(csv.DictReader(src))


class FixedView:
    """Toy fixture for opening arithmetic only. The EVM run uses actual Grumpkin."""

    @staticmethod
    def multiply(key, point):
        return point[0] * key, point[1] * key


class LogTests(TestCase):
    def setUp(self):
        self.me = Wallet(0, 0, 12, 8)
        self.d = Directory(
            [Entry(17 + i, (2 + i, 3 + i)) for i in range(8)], 31337, 4660
        )
        self.key = self.me.key(self.d)

    def incoming(self, number, value, recipient):
        z = FixedView.multiply(self.me.viewing, (number, 1))
        c = commitment(self.d.entries[recipient].leaf, digest(10, *z, size=32), value)
        notice = value ^ (digest(11, *z, size=32) % LIMIT)
        return Record(100 + number, c, 0, number, 1, notice)

    def outgoing(self, number, value, version):
        tag = digest(6, self.key, version)
        debit = value ^ (digest(7, self.key, number) % LIMIT)
        return Record(tag, number, debit, number, 1, 0)

    def test_replay(self):
        history = [
            self.incoming(1, 30, 0),
            self.incoming(2, 90, 1),
            self.outgoing(3, 20, 0),
            self.outgoing(4, 0, 1),
            self.incoming(5, 5, 0),
        ]
        funds, count, anchor, credits, _, _ = self.me.scan(self.d, history, FixedView)
        self.assertEqual((funds, count, credits), (15, 2, [30, 0, 0, 0, 5]))
        with self.assertRaises(ValueError):
            self.me.prepare(self.d, history, FixedView, 1, 16, 2)
        proofs, tag = self.me.prepare(self.d, history, FixedView, 1, 15, 2)
        self.assertEqual(tag, digest(6, self.key, 2))
        self.assertEqual(proofs[-1]["prefix"], anchor)
        self.assertEqual([x["height"] for x in proofs], [2, 4, 5])
        self.assertEqual([x["count"] for x in proofs], [0, 0, 2])
        self.assertEqual([x["carried"] for x in proofs], [0, 30, 10])
        for a, b in zip(proofs, proofs[1:]):
            self.assertEqual((a["prefix"], a["after"]), (b["prior"], b["before"]))
            self.assertEqual(
                b["before"],
                digest(
                    12,
                    digest(13, self.d.entries[0].leaf, b["old_blind"]),
                    b["carried"] * LIMIT + b["count"],
                ),
            )

    def test_boundaries_and_rotation(self):
        rows = [self.incoming(i, 1, 0) for i in range(1, 11)]
        for count in range(11):
            a, t = self.me.prepare(self.d, rows[:count], FixedView, 2, 0, 4)
            b, u = self.me.prepare(self.d, rows[:count], FixedView, 3, count, 4)
            self.assertEqual(t, u)
            self.assertEqual(len(a), max(1, (count + 3) // 4))
            self.assertEqual(a[0]["before"], 0)
            self.assertEqual(a[-1]["after"], 0)
            self.assertEqual(
                [v for p in a for v in p["tags"] if v], [x.tag for x in rows[:count]]
            )
            self.assertEqual([p["prefix"] for p in a], [p["prefix"] for p in b])
            for x, y in zip(a[:-1], b[:-1]):
                self.assertNotEqual(x["after"], y["after"])

    def test_payment_orders(self):
        rows = load("schedules.csv")
        self.assertEqual(len(rows), 132)
        for order in permutations(["pay", "change", "cancel", "credit"]):
            sub = [x for x in rows if x["schedule"] == " ".join(order)]
            self.assertEqual([x["packet"] for x in sub], [*order, order[0]])
            seen = set()
            for row in sub:
                payer = int(row["packet"] == "credit")
                self.assertEqual(int(row["accepted"]), int(payer not in seen))
                seen.add(payer)
                self.assertEqual(int(row["head"]), len(seen))
        full = [x for x in rows if x["schedule"] == "full"]
        self.assertEqual(
            [int(x["reference"]) for x in full], [0, 0, 1, 0, 3, 4, 5, 6, 7, 8, 9, 0]
        )
        self.assertEqual(
            [int(x["accepted"]) for x in full], [1, 1, 1, 0, 1, 1, 1, 1, 1, 1, 1, 0]
        )
        for row in rows:
            count = max(1, (int(row["reference"]) + 3) // 4)
            self.assertEqual(int(row["proof_bytes"]), 9536 * count)
            self.assertEqual(int(row["call_bytes"]), 132 + count * (9536 + 15 * 32))

    def test_paired(self):
        rows = load("paired.csv")
        self.assertEqual(len(rows), 12)
        for i, (a, b) in enumerate(zip(rows[:6], rows[6:])):
            self.assertEqual((a.pop("world"), b.pop("world")), ("0", "1"))
            for row in (a, b):
                row.pop("gas")
            self.assertEqual(a, b)
            self.assertEqual(a["exposed"], "[(5, 2)]" if i == 5 else "[]")
            self.assertEqual(int(a["label"]), [0, 1, 0, 0, 2, 3][i])
            self.assertEqual(int(a["accepted"]), [1, 1, 0, 0, 1, 1][i])

    def test_profiles(self):
        rows = load("profiles.csv")
        self.assertEqual(len(rows), 36)
        for n, w in [(8, 4), (256, 4), (256, 8), (256, 16)]:
            g = [r for r in rows if int(r["registry"]) == n and int(r["stride"]) == w]
            self.assertEqual(len(g), 9)
            self.assertEqual(len(set(r["gates"] for r in g)), 1)
            self.assertEqual([int(r["reference"]) for r in g], [0, 1, 2] * 3)
            self.assertEqual([int(r["trial"]) for r in g], [1] * 3 + [2] * 3 + [3] * 3)
            for r in g:
                self.assertEqual(int(r["accepted"]), 1)
                self.assertEqual(
                    int(r["call_bytes"]), 132 + int(r["proof_bytes"]) + 15 * 32
                )
                for f in ("gas", "witness_ms", "prove_ms"):
                    self.assertGreater(float(r[f]), 0)


if __name__ == "__main__":
    main()
