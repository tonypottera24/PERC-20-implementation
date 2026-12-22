"""Outbox policy tests. These use dummy proof bytes. See benchmark_wallet for EVM tests."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sqlite3
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Barrier
from unittest import TestCase, main

from private_wallet import MAX, Outbox, Refused, SELECTOR, ZERO, decode


def word(i):
    return i.to_bytes(32, "big")


def tag(v):
    return word(v + 1)


def packet(ids=(1, 2, 3, 4), version=0, chain=1, registry=2, proof=b"demo", label=None):
    m = len(ids)
    inputs = (
        word(chain)
        + word(registry)
        + ZERO * (10 * m)
        + (tag(version) if label is None else label)
        + ZERO * (8 * m)
    )
    head, tail = ZERO, b""
    for n, payload in [(m, b"".join(map(word, ids))), (0, b""), (len(proof), proof), (3 + 18 * m, inputs)]:
        head += word(160 + len(tail))
        tail += word(n) + payload + bytes(-len(payload) % 32)
    return "0x" + (SELECTOR + head + tail).hex()


class TestOutbox(TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "local wallet.sqlite"
        self.wallet = self.open()
        self.wallet.create(0)

    def open(self):
        return Outbox(self.path, 1, 2, 1, tag)

    def test_restart_pause_and_rotation(self):
        first = self.wallet.release(0, packet(), handle="pay")
        with self.assertRaises(FileExistsError):
            self.open().create(0)
        self.open().pause(0)
        with self.assertRaises(Refused):
            self.open().retry(0)
        with self.assertRaises(Refused):
            self.wallet.release(0, packet(), compete=True)
        self.open().pause(0, False)
        self.assertEqual(self.open().retry(0), first)
        for ids in [(0, 1, 5, 6), (1, 2), (1, 2, 3, 4, 5, 6, 7, 8)]:
            with self.assertRaises(Refused):
                self.open().release(0, packet(ids), compete=True)
        change = packet(proof=b"fresh")
        with self.assertRaises(Refused):
            self.open().release(0, change)
        self.assertEqual(self.open().release(0, change, compete=True), change)
        self.assertEqual(self.wallet.retry(0), change)
        with self.assertRaises(Refused):
            self.wallet.release(0, packet(proof=b"other"), handle="pay", compete=True)
        for invalid in (
            (ZERO, first),
            None,
            (b"x", change),
            (word(1), packet(proof=b"unreleased")),
            (word(1), packet(version=1)),
        ):
            with self.assertRaises(Refused):
                self.wallet.advance(0, lambda _: invalid)

        def failed(_):
            raise TimeoutError()

        with self.assertRaises(TimeoutError):
            self.wallet.advance(0, failed)
        self.assertEqual(self.open().retry(0), change)
        self.wallet.pause(0)
        self.assertIsNone(self.open().last_result())
        self.assertEqual(self.open().advance(0, lambda t: (word(2), first) if t == tag(0) else None), 1)
        self.assertEqual(self.open().last_result(), (0, "pay"))
        with self.assertRaises(Refused):
            self.wallet.retry(0)
        with self.assertRaises(Refused):
            self.wallet.release(1, first)
        nxt = packet((0, 1, 5, 6), 1)
        self.assertEqual(self.open().release(1, nxt), nxt)
        with self.assertRaises(Refused):
            self.wallet.advance(0, lambda _: (word(2), first))
        self.assertEqual(self.wallet.retry(1), nxt)

    def test_refusals_leave_no_pin(self):
        good = packet()
        for data in (
            packet((2, 3, 4, 5)),
            packet((1, 2, 2, 4)),
            packet((2, 1, 3, 4)),
            packet(chain=2),
            packet(registry=3),
            packet(version=1),
            packet(label=ZERO),
            good[:-64],
            good + "00" * 32,
            "0x" + "00" * 4 + good[10:],
            packet(proof=b""),
        ):
            with self.assertRaises(Refused):
                self.open().release(0, data)
        with self.assertRaises(Refused):
            self.wallet.release(0, good, compete=True)
        self.assertEqual(self.wallet.release(0, good), good)
        for args in [(1, 3, 1), (1, 2, 2), (3, 2, 1)]:
            with self.assertRaises(Refused):
                Outbox(self.path, *args, tag).retry(0)
        with self.assertRaises(Refused):
            Outbox(self.path, 1, 2, 1, lambda _: ZERO).retry(0)

    def test_simultaneous_writers(self):
        gate = Barrier(2)

        def propose(data):
            w = self.open()
            gate.wait(timeout=10)
            try:
                return w.release(0, data)
            except Refused:
                return None

        with ThreadPoolExecutor(max_workers=2) as workers:
            results = list(workers.map(propose, [packet(), packet((0, 1, 5, 6))]))
        issued = [data for data in results if data]
        self.assertEqual(issued, [self.wallet.retry(0)])
        self.assertEqual(decode(issued[0])[2], tag(0))

    def test_exit_before_relay(self):
        # Process dies after committing the first release and before any network send.
        code = """
import os, sys
from private_wallet import Outbox
from test_private_wallet import packet, tag
Outbox(sys.argv[1],1,2,1,tag).release(0,packet())
os._exit(17)
"""
        child = subprocess.run([sys.executable, "-c", code, str(self.path)], cwd=Path(__file__).parent)
        self.assertEqual(child.returncode, 17)
        self.assertEqual(self.open().retry(0), packet())
        with self.assertRaises(Refused):
            self.open().release(0, packet((0, 1, 5, 6)), compete=True)

    def test_missing_database(self):
        w = Outbox(self.path.parent / "missing", 1, 2, 1, tag)
        with self.assertRaises(sqlite3.OperationalError):
            w.release(0, packet())
        self.assertFalse(w.path.exists())

    def test_uint64(self):
        w = Outbox(self.path.parent / "last", 1, 2, 1, tag)
        w.create(MAX - 1)
        w.release(MAX - 1, packet(version=MAX - 1))
        self.assertEqual(w.advance(MAX - 1, lambda _: (word(123), packet(version=MAX - 1))), MAX)
        with self.assertRaises(Refused):
            w.release(MAX, packet(version=MAX))


if __name__ == "__main__":
    main()
