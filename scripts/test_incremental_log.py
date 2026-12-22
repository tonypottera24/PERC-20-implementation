"""Fast wallet state-machine tests and checks on the published scale study."""

import csv
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from nacl.exceptions import CryptoError

from benchmark_incremental_log import HEIGHTS, SIZES, history, setup
from incremental_log import Head, IncrementalWallet
from log_wallet import Directory
from recursive_log import Checkpoint


class TestCurve:
    """A toy commutative operation for counting wallet reads. No cryptographic claims."""

    def __init__(self):
        self.count = 0

    def multiply(self, secret, point=None):
        x, y = point or (1, 2)
        return x * secret % (2**127 - 1), y * secret % (2**127 - 1)

    def many(self, keys, points=None):
        self.count += len(keys)
        return [
            self.multiply(key, None if points is None else points[i])
            for i, key in enumerate(keys)
        ]


class TestProver:
    """Exercise the storage interface only. Benchmarks use actual proofs."""

    base = [1] * 116
    step = [2] * 116

    def __init__(self):
        self.blocks = []

    def extend(self, part, previous):
        if previous and not previous.fits(part):
            raise ValueError("discontinuous checkpoint")
        if (
            bool(previous) != bool(part["start"])
            or part["height"] - part["start"] != len(part["tags"])
            or not part["after"]
        ):
            raise ValueError("expected one complete block")
        self.blocks.append(part["height"])
        return (
            Checkpoint(
                tuple(part[k] for k in ("chain", "pool", "registry")),
                part["payer"],
                part["height"],
                part["prefix"],
                part["after"],
                part["new_blind"],
                [0] * 458,
            ),
            0,
            0,
        )


class WalletTests(unittest.TestCase):
    key = bytes(range(32))

    def setUp(self):
        self.curve = TestCurve()
        self.accounts, self.d = setup(8, self.curve)
        self.records, self.heads = history(self.accounts, self.d, self.curve, 128)
        self.prover = TestProver()

    def wallet(self, i=0, width=4, d=None, prover=None):
        return IncrementalWallet(
            self.accounts[i], d or self.d, self.curve, prover or self.prover, width
        )

    def test_partition_and_restoration(self):
        for width in (1, 2, 4, 11, 48):
            for batch in (1, 7, 23, 128):
                with self.subTest(width=width, batch=batch):
                    wallet = self.wallet(width=width)
                    full = self.accounts[0].scan(self.d, self.records, self.curve)
                    self.curve.count = 0
                    self.prover.blocks.clear()
                    for a in range(0, 128, batch):
                        b = min(a + batch, 128)
                        wallet.sync(
                            self.heads[a], iter(self.records[a:b]), self.heads[b]
                        )
                        state = wallet.state
                        self.assertEqual(state.cursors[-1], full[5][b])
                        self.assertEqual(
                            state.offset, max(0, (b - 1) // width - 1) * width
                        )
                        self.assertLessEqual(len(state.rows), 2 * width)
                        self.assertEqual(
                            list(state.rows), self.records[state.offset : b]
                        )
                        self.assertEqual(list(state.amounts), full[3][state.offset : b])
                        self.assertEqual(list(state.salts), full[4][state.offset : b])
                        blob = wallet.seal(self.key)
                        self.assertEqual(
                            len(blob),
                            200
                            + 256 * len(state.rows)
                            + 14720 * int(bool(state.offset)),
                        )
                        wallet = self.wallet(width=width)
                        wallet.restore(self.key, blob, self.heads[b])
                        self.assertEqual(wallet.state, state)
                    self.assertEqual(self.curve.count, 128)
                    self.assertEqual(
                        self.prover.blocks,
                        list(range(width, wallet.state.offset + 1, width)),
                    )
                    parts, tag, checkpoint = wallet.prepare(7, 1)
                    self.assertEqual(self.curve.count, 128)
                    self.assertEqual(len(parts), 2)
                    original, expected = self.accounts[0].prepare(
                        self.d, self.records, self.curve, 7, 1, width
                    )
                    self.assertEqual(tag, expected)
                    self.assertTrue(checkpoint.fits(parts[0]))
                    for x, y in zip(parts, original[-2:], strict=True):
                        for k in x.keys() - {
                            "ephemeral",
                            "old_blind",
                            "new_blind",
                            "before",
                            "after",
                        }:
                            self.assertEqual(x[k], y[k], k)

    def test_storage_and_binding(self):
        wallet = self.wallet()
        wallet.sync(self.heads[0], self.records[:21], self.heads[21])
        with TemporaryDirectory() as folder:
            path = Path(folder) / "private.bin"
            size = wallet.save(path, self.key)
            sealed = path.read_bytes()
            self.assertEqual(size, len(sealed))
            self.assertEqual(path.stat().st_mode & 0o077, 0)
            wallet.save(path, self.key)
            self.assertNotEqual(sealed, path.read_bytes())
            different = Directory(self.d.entries, self.d.chain + 1, self.d.pool)
            other = TestProver()
            other.step = [3] * 116
            for fresh in (
                self.wallet(i=1),
                self.wallet(width=5),
                self.wallet(d=different),
                self.wallet(prover=other),
            ):
                with self.assertRaises(ValueError):
                    fresh.restore(self.key, sealed, self.heads[21])
                self.assertEqual(fresh.state.head, self.heads[0])
            for expected in (self.heads[22], Head(21, 0)):
                with self.assertRaises(ValueError):
                    self.wallet().restore(self.key, sealed, expected)
            with self.assertRaises(CryptoError):
                self.wallet().restore(self.key, sealed[:-1], self.heads[21])
            recovered = self.wallet()
            recovered.restore(self.key, path.read_bytes(), self.heads[21])
            self.assertEqual(recovered.state, wallet.state)

    def test_atomic_update(self):
        wallet = self.wallet()
        wallet.sync(self.heads[0], self.records[:8], self.heads[8])
        saved = wallet.state
        for a, rows, end in [
            (7, self.records[7:10], self.heads[10]),
            (8, self.records[8:10], self.heads[11]),
            (8, self.records[8:10], Head(10, 0)),
            (8, self.records[8:11], self.heads[10]),
            (8, [None], self.heads[8]),
            (8, [], self.heads[7]),
        ]:
            with self.assertRaises(ValueError):
                wallet.sync(self.heads[a], iter(rows), end)
            self.assertIs(wallet.state, saved)
        wallet.sync(self.heads[8], self.records[8:12], self.heads[12])
        self.assertEqual(wallet.state.head, self.heads[12])

    def test_repeated_preparation(self):
        wallet = self.wallet()
        wallet.sync(self.heads[0], self.records[:20], self.heads[20])
        before = wallet.state
        x, tag, c = wallet.prepare(2, 1)
        y, tag2, d = wallet.prepare(3, 0)
        self.assertEqual(tag, tag2)
        self.assertEqual(c, d)
        self.assertNotEqual(x[0]["after"], y[0]["after"])
        self.assertNotEqual(x[1]["ephemeral"], y[1]["ephemeral"])
        self.assertIs(wallet.state, before)
        with self.assertRaises(ValueError):
            wallet.prepare(7, 2)

    def test_genesis(self):
        wallet = self.wallet()
        wallet.sync(self.heads[0], [], self.heads[0])
        recovered = self.wallet()
        recovered.restore(self.key, wallet.seal(self.key), self.heads[0])
        self.assertEqual(recovered.state, wallet.state)
        parts, _, prefix = recovered.prepare(1, 1)
        self.assertIsNone(prefix)
        self.assertEqual(len(parts), 1)
        self.assertEqual(parts[0]["height"], 0)


def read(name):
    with (Path(__file__).resolve().parents[1] / "benchmarks/private-log" / name).open(
        newline=""
    ) as f:
        return list(csv.DictReader(f))


class Measurements(unittest.TestCase):
    def test_scale(self):
        for n in SIZES:
            rows = read(f"scale-{n}.csv")
            self.assertEqual([int(r["history"]) for r in rows], list(HEIGHTS))
            elapsed = 0
            for row in rows:
                h, w = int(row["history"]), int(row["stride"])
                self.assertEqual((int(row["accounts"]), w), (n, 48))
                self.assertEqual(
                    (int(row["accepted"]), int(row["reference"]), int(row["head"])),
                    (1, h, h + 1),
                )
                k = max(0, (h - 1) // w - 1)
                self.assertEqual(int(row["blocks"]), k)
                self.assertEqual(int(row["resumed"]), k * w)
                self.assertEqual(int(row["retained"]), h - k * w)
                self.assertEqual(int(row["delta_blocks"]), 0)
                self.assertEqual(
                    int(row["sealed_bytes"]),
                    200 + 256 * (h - k * w) + 14720 * int(k > 0),
                )
                self.assertEqual(
                    int(row["call_bytes"]), int(row["proof_bytes"]) + 132 + 32 * 11
                )
                self.assertGreater(int(row["child_peak_kib"]), 0)
                self.assertGreater(int(row["window_bytes"]), 0)
                self.assertGreater(float(row["cumulative_sync_ms"]), elapsed)
                elapsed = float(row["cumulative_sync_ms"])
                self.assertTrue(
                    0 < float(row["payment_prove_ms"]) <= float(row["payment_wall_ms"])
                )
                self.assertGreater(float(row["gas"]), 0)

    def test_rollover(self):
        rows = read("rollover.csv")
        self.assertEqual(len(rows), 18)
        for trial in (1, 2, 3):
            samples = [r for r in rows if int(r["trial"]) == trial]
            self.assertEqual(
                [int(r["history"]) for r in samples], [96, 97, 98, 144, 145, 146]
            )
            for r in samples:
                h = int(r["history"])
                self.assertEqual(int(r["blocks"]), int(h in (97, 145)))
                self.assertEqual(int(r["offset"]) + int(r["retained"]), h)
                self.assertLessEqual(int(r["retained"]), 96)
                self.assertTrue(float(r["one_event_ms"]) >= float(r["prove_ms"]))

    def test_live(self):
        rows = read("live.csv")
        self.assertEqual(len(rows), 16)
        for h, row in enumerate(rows):
            self.assertEqual(
                (
                    int(row["issuer"]),
                    int(row["reference"]),
                    int(row["head"]),
                    int(row["accepted"]),
                ),
                (h % 2, h, h + 1, 1),
            )
            self.assertEqual(int(row["offset"]), max(0, h // 4 - 1) * 4)


if __name__ == "__main__":
    unittest.main()
