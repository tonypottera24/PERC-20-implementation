"""Consistency, bounded storage and restart checks for the deferred wallet."""

from unittest import TestCase, main
from unittest.mock import patch
from nacl.exceptions import CryptoError

from benchmark_incremental_log import history, setup
from deferred_log import DeferredWallet
from incremental_log import Head, IncrementalWallet
from test_incremental_log import TestCurve, TestProver


class DeferredTests(TestCase):
    key = bytes(range(32))

    def setUp(self):
        self.curve = TestCurve()
        self.actors, self.directory = setup(8, self.curve)
        self.rows, self.heads = history(self.actors, self.directory, self.curve, 129)
        self.prover = TestProver()

    def client(self, i=0, w=4):
        return DeferredWallet(
            self.actors[i], self.directory, self.curve, self.prover, w
        )

    def test_display_and_partitions(self):
        for i in [0, 1, 7]:
            full = self.actors[i].scan(self.directory, self.rows, self.curve)
            for width in (1, 4, 11, 48):
                with self.subTest(account=i, width=width):
                    self.prover.blocks.clear()
                    view = self.client(i, width)
                    self.curve.count = 0
                    size = len(view.seal(self.key))
                    a = 0
                    for b in (1, 8, 16, 63, 128, 129):
                        view.observe(self.heads[a], iter(self.rows[a:b]), self.heads[b])
                        self.assertEqual(view.cursor, full[5][b])
                        self.assertEqual(view.saved, self.heads[0])
                        self.assertEqual(len(view.seal(self.key)), size)
                        a = b
                    self.assertEqual(self.prover.blocks, [])
                    self.assertEqual(self.curve.count, 129)
                    self.assertEqual(size, 200 + 40 + 224 + len(b"PERC20-deferred-v1"))
                    pending = view.pending_blocks
                    replay = view.catch_up(iter(self.rows))
                    self.assertEqual(replay["blocks"], pending)
                    self.assertEqual(view.pending_blocks, 0)
                    self.assertEqual(self.curve.count, 258)
                    k = max(0, 128 // width - 1)
                    self.assertEqual(replay["blocks"], k)
                    self.assertEqual(view.offset, k * width)
                    self.assertEqual(view.head, view.saved)
                    self.assertEqual(view.cursor, full[:3])
                    self.assertEqual(view.catch_up([])["blocks"], 0)
                    self.assertEqual(len(self.prover.blocks), k)

    def test_background_restart(self):
        for split in (0, 1, 8, 9, 12, 13, 17, 64, 120, 129):
            self.prover.blocks.clear()
            client = self.client()
            client.observe(self.heads[0], self.rows[:split], self.heads[split])
            client.catch_up(self.rows[:split])
            client.observe(self.heads[split], self.rows[split:], self.heads[-1])
            blob = client.seal(self.key)
            restored = self.client()
            restored.restore(self.key, blob, self.heads[-1])
            self.assertEqual(restored.saved, self.heads[split])
            self.assertEqual(restored.cursor, client.cursor)
            pending = restored.pending_blocks
            self.assertEqual(restored.catch_up(self.rows[split:])["blocks"], pending)
            self.assertEqual(self.prover.blocks, list(range(4, 125, 4)))
            self.assertEqual(restored.saved, self.heads[-1])
            self.assertEqual(restored.offset, 124)
            refreshed = self.client()
            refreshed.restore(self.key, restored.seal(self.key), restored.head)
            self.assertEqual(refreshed.cursor, restored.cursor)

    def test_precompute_on_demand(self):
        view = self.client()
        for h, row in enumerate(self.rows, 1):
            view.observe(view.head, [row], self.heads[h])
            if view.pending_blocks > 1:
                refresh = view.catch_up(self.rows[view.saved.height : h])
                self.assertEqual(refresh["blocks"], 2)
            self.assertLessEqual(view.pending_blocks, 1)
        view.catch_up(self.rows[view.saved.height :])
        self.assertEqual(self.prover.blocks, list(range(4, 125, 4)))

    def test_observe_is_atomic(self):
        v = self.client()
        v.observe(self.heads[0], self.rows[:4], self.heads[4])
        before = (v.head, v.saved, v.cursor)
        for a, rows, end in [
            (3, self.rows[3:5], self.heads[5]),
            (4, self.rows[4:5], self.heads[7]),
            (4, self.rows[4:9], self.heads[8]),
            (4, self.rows[4:8], Head(8, 0)),
            (4, [], self.heads[2]),
        ]:
            with self.assertRaises(ValueError):
                v.observe(self.heads[a], iter(rows), end)
            self.assertEqual((v.head, v.saved, v.cursor), before)
        self.assertEqual(self.prover.blocks, [])
        v.catch_up(self.rows[:4])

    def test_refresh_rechecks_notices_and_commits_atomically(self):
        v = self.client(7)
        v.observe(self.heads[0], self.rows[:16], self.heads[16])
        before = (v.head, v.saved, v.cursor, v.offset)
        changed = self.rows[:16]
        changed[-1] = changed[-1]._replace(notice=changed[-1].notice ^ 1)
        for rows in (self.rows[:15], self.rows[:17], changed):
            with self.assertRaises(ValueError):
                v.catch_up(iter(rows))
            self.assertEqual((v.head, v.saved, v.cursor, v.offset), before)
        with patch.object(self.prover, "extend", side_effect=RuntimeError):
            with self.assertRaises(RuntimeError):
                v.catch_up(self.rows[:16])
        self.assertEqual((v.head, v.saved, v.cursor, v.offset), before)
        self.assertEqual(v.catch_up(self.rows[:16])["blocks"], 2)

    def test_binding(self):
        view = self.client()
        view.observe(view.head, self.rows[:16], self.heads[16])
        blob = view.seal(self.key)
        for other, expected in (
            (self.client(), self.heads[15]),
            (self.client(), Head(16, 0)),
            (self.client(1), view.head),
            (self.client(w=5), view.head),
        ):
            with self.assertRaises(ValueError):
                other.restore(self.key, blob, expected)
            self.assertEqual(other.head, self.heads[0])
        with self.assertRaises(CryptoError):
            view.restore(self.key, blob[:-1], view.head)
        self.assertNotEqual(view.seal(self.key), blob)

    def test_cannot_issue_from_stale_saved_window(self):
        v = self.client()
        v.observe(v.head, self.rows[:16], self.heads[16])
        with patch.object(IncrementalWallet, "prove", autospec=True) as issue:
            for recipient, value, records in (
                (1, 1, None),
                (1, 1, []),
                (0, 1, self.rows[:16]),
                (1, 2, self.rows[:16]),
                (1, -1, self.rows[:16]),
            ):
                with self.assertRaises(ValueError):
                    v.prove(recipient, value, None, records)
            issue.assert_not_called()
            self.assertEqual(self.prover.blocks, [])
            v.prove(1, 1, None, iter(self.rows[:16]))
            self.assertEqual(issue.call_args.args[0].state.head, self.heads[16])
            self.assertEqual(self.prover.blocks, [4, 8])
            v.prove(2, 0, None)
            self.assertEqual(self.prover.blocks, [4, 8])
            self.assertEqual(issue.call_count, 2)


if __name__ == "__main__":
    main()
