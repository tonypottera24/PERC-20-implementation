"""Functional tests for finite lag, partial maintenance, and payment after restart."""

from unittest import TestCase, main
from unittest.mock import patch

from nacl.exceptions import CryptoError

from benchmark_incremental_log import history, setup
from deferred_log import DeferredWallet
from incremental_log import Head, IncrementalWallet
from test_incremental_log import TestCurve, TestProver


def blocks(h, w):
    return sum(1 for _ in range(2 * w + 1, h + 1, w))


class LagTests(TestCase):
    key = bytes(range(32))

    def setUp(self):
        self.curve, self.prover = TestCurve(), TestProver()
        self.actors, self.directory = setup(8, self.curve)
        self.rows, self.heads = history(self.actors, self.directory, self.curve, 131)
        self.reads = []

    def client(self, w=4, i=0):
        return DeferredWallet(
            self.actors[i], self.directory, self.curve, self.prover, w
        )

    def read(self, a, b):
        self.reads.append((a, b))
        return iter(self.rows[a:b])

    def update(self, view, h, lag):
        a = view.head.height
        view.observe(view.head, self.rows[a:h], self.heads[h])
        return view.maintain(lag, self.heads.__getitem__, self.read)

    def test_all_schedules_match_full_replay(self):
        for i in (0, 6):
            full = self.actors[i].scan(self.directory, self.rows, self.curve)
            for w in (1, 4, 11, 48):
                for lag in (0, 1, 2, 4, None):
                    with self.subTest(i=i, w=w, lag=lag):
                        view = self.client(w, i)
                        self.prover.blocks.clear()
                        self.reads.clear()
                        last = 0
                        for h in (0, 4, 9, 10, 37, 64, 96, 97, 129, 131):
                            stats = self.update(view, h, lag)
                            t = 0 if lag is None else max(0, h - lag * w)
                            self.assertEqual(view.cursor, full[5][h])
                            self.assertEqual(view.saved, self.heads[t])
                            self.assertEqual(
                                view.pending_blocks, blocks(h, w) - blocks(t, w)
                            )
                            self.assertEqual(
                                stats["blocks"], blocks(t, w) - blocks(last, w)
                            )
                            self.assertEqual(view.offset, blocks(t, w) * w)
                            if lag is not None:
                                self.assertLessEqual(view.pending_blocks, lag)
                                self.assertLessEqual(h - t, lag * w)
                            last = t
                            resumed = self.client(w, i)
                            resumed.restore(
                                self.key, view.seal(self.key), self.heads[h]
                            )
                            view = resumed
                        due = view.pending_blocks
                        self.assertEqual(
                            view.catch_up(self.read(last, 131))["blocks"], due
                        )
                        self.assertEqual(view.saved, self.heads[-1])
                        self.assertEqual(view.cursor, full[:3])
                        self.assertEqual(
                            self.prover.blocks,
                            list(range(w, blocks(131, w) * w + 1, w)),
                        )
                        self.assertEqual(
                            [k for a, b in self.reads for k in range(a, b)],
                            list(range(131)),
                        )

    def test_switching_limits_never_discards_maintenance(self):
        view = self.client()
        for h, lag, t in [
            (25, None, 0),
            (25, 4, 9),
            (25, 1, 21),
            (25, 4, 21),
            (27, None, 21),
            (27, 0, 27),
            (61, 2, 53),
            (131, 1, 127),
        ]:
            self.update(view, h, lag)
            self.assertEqual(view.saved, self.heads[t])
            before = len(self.reads)
            self.assertEqual(
                view.maintain(lag, self.heads.__getitem__, self.read)["blocks"], 0
            )
            self.assertEqual(len(self.reads), before)
        view.catch_up(self.read(view.saved.height, 131))
        self.assertEqual(self.prover.blocks, list(range(4, 125, 4)))

    def test_partial_recovery_before_first_certificate(self):
        v = self.client()
        self.update(v, 5, 1)
        self.assertEqual(v.saved.height, 1)
        self.assertEqual(v.offset, 0)
        self.assertEqual(v.pending_blocks, 0)
        with self.assertRaises(ValueError):
            v.prove(1, 0, None)
        reopened = self.client()
        reopened.restore(self.key, v.seal(self.key), v.head)
        stats = reopened.catch_up(self.read(1, 5))
        self.assertEqual(stats["blocks"], 0)
        self.assertEqual(reopened.saved, v.head)

    def test_only_completed_maintenance_is_bounded(self):
        v = self.client()
        self.update(v, 24, 2)
        saved = v.saved
        v.observe(v.head, self.rows[24:64], self.heads[64])
        self.assertGreater(v.pending_blocks, 2)
        with patch.object(self.prover, "extend", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                v.maintain(2, self.heads.__getitem__, self.read)
        self.assertEqual(v.saved, saved)
        self.assertGreater(v.pending_blocks, 2)
        with self.assertRaises(ValueError):
            v.maintain(2, lambda h: self.heads[h - 1], self.read)
        with self.assertRaises(ValueError):
            v.maintain(2, lambda h: Head(h, 0), self.read)
        with self.assertRaises(ValueError):
            v.maintain(2, self.heads.__getitem__, lambda a, b: self.read(a, b - 1))
        self.assertEqual(v.saved, saved)
        self.update(v, 64, 2)
        self.assertEqual(v.pending_blocks, 2)
        self.assertEqual(v.saved, self.heads[56])
        v.catch_up(self.read(56, 64))

    def test_full_receipt_stamp_across_partial_restart(self):
        view = self.client(i=7)
        view.observe(view.head, self.rows[:32], self.heads[32])
        changed = self.rows[:24]
        changed[0] = changed[0]._replace(notice=changed[0].notice ^ 1)
        # A partial public prefix does not cover the credit notice. Equality of
        # the complete local projection is required before any issuance.
        view.maintain(2, self.heads.__getitem__, lambda a, b: iter(changed))
        restored = self.client(i=7)
        restored.restore(self.key, view.seal(self.key), view.head)
        with patch.object(IncrementalWallet, "prove") as proof:
            with self.assertRaisesRegex(ValueError, "replay disagrees"):
                restored.prove(1, 0, None, self.read(24, 32))
            proof.assert_not_called()
        self.assertEqual(restored.saved, self.heads[24])

    def test_cache_binding(self):
        v = self.client()
        self.update(v, 31, 2)
        blob = v.seal(self.key)
        for i, w, end in ((0, 4, 30), (0, 3, 31), (1, 4, 31)):
            other = self.client(w, i)
            with self.assertRaises(ValueError):
                other.restore(self.key, blob, self.heads[end])
            self.assertEqual(other.head, self.heads[0])
        with self.assertRaises(CryptoError):
            v.restore(self.key, blob[:-1], v.head)

    def test_payment_then_repeat(self):
        v = self.client()
        self.update(v, 52, 2)
        self.assertEqual(v.pending_blocks, 2)
        with patch.object(IncrementalWallet, "prove", autospec=True) as issue:
            v.prove(1, 1, None, self.read(44, 52))
            self.assertEqual(issue.call_args.args[0].state.head, self.heads[52])
            v.prove(2, 0, None)
            self.assertEqual(issue.call_count, 2)
        self.assertEqual(v.pending_blocks, 0)
        self.update(v, 54, 1)
        self.assertEqual(v.saved.height, 52)
        self.assertEqual(v.pending_blocks, 1)

    def test_invalid_limit_and_no_reads(self):
        v = self.client()
        self.update(v, 24, None)
        for invalid in (-1, True, 1.5, "2"):
            with self.assertRaises(ValueError):
                v.maintain(invalid, self.heads.__getitem__, self.read)
        self.assertEqual(self.reads, [])
        self.assertEqual(v.target(None), 0)
        self.assertEqual(v.target(0), 24)


if __name__ == "__main__":
    main()
