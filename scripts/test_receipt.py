"""Notification and cursor tests with dummy calldata. Real openings run in benchmark_receipt."""

from dataclasses import replace
from unittest import TestCase, main

from nacl.public import PrivateKey

from private_receipt import BOX_BYTES, Finalized, Opening, open_box, seal, word
from private_wallet import MAX, Refused, ZERO
from receipt_client import issue
from test_private_wallet import packet


class ReceiptTest(TestCase):
    def setUp(self):
        keys = [PrivateKey.generate() for _ in range(6)]
        self.keys = list(map(bytes, keys))
        self.directory = [bytes(k.public_key) for k in keys]
        self.old = Opening(1, 2, 2, 0, 0, word(9))
        self.event = Finalized(self.old.root, word(10), packet(), bytes(320 * 6))
        self.vector = seal(self.event.call, self.directory, 2, 30)

    def receive(self, old=None, event=None, vector=None, **kw):
        def check(secret, key, delta, live, debit, amount, balance, version):
            self.assertEqual((secret, key, delta, live), (7, bytes(64), bytes(256), bytes(256)))
            if (debit, amount, balance, version) != (False, 30, 30, 0):
                raise Refused("bad opening")

        return (old or self.old).sync(
            event or self.event, self.vector if vector is None else vector, self.keys[2], 7, check, **kw
        )

    def test_equal_slots_including_zero_and_max(self):
        for credit in (0, 1, 30, MAX):
            v = seal(self.event.call, self.directory, 2, credit)
            self.assertEqual(len(v), 88 * 4)
            self.assertEqual(
                [open_box(self.event.call, v, i, self.keys[i]) for i in range(1, 5)], [0, credit, 0, 0]
            )
        self.assertNotEqual(seal(self.event.call, self.directory, 2, 30), self.vector)

    def test_full_call_binding_including_competitor(self):
        for other in (
            packet(chain=2),
            packet(registry=7),
            packet(version=1),
            packet(proof=b"another"),
            packet(ids=(1, 2, 4, 5)),
        ):
            with self.assertRaises(Refused):
                open_box(other, self.vector, 2, self.keys[2])

    def test_account_binding_even_with_shared_test_key(self):
        directory = [self.directory[2]] * 6
        v = seal(self.event.call, directory, 2, 30)
        swapped = v[BOX_BYTES : 2 * BOX_BYTES] + v[:BOX_BYTES] + v[2 * BOX_BYTES :]
        with self.assertRaises(Refused):
            self.receive(vector=swapped)

    def test_wrong_key_missing_and_corrupt(self):
        with self.assertRaises(Refused):
            open_box(self.event.call, self.vector, 2, self.keys[3])
        damaged = bytearray(self.vector)
        damaged[BOX_BYTES + 50] ^= 1
        for vector in (b"", self.vector[:-1], self.vector + b"x", bytes(damaged)):
            with self.assertRaises(Refused):
                self.receive(vector=vector)

    def test_untrusted_plaintext_and_prior(self):
        for amount in (0, 29, 31, MAX):
            with self.assertRaises(Refused):
                self.receive(vector=seal(self.event.call, self.directory, 2, amount))
        with self.assertRaises(Refused):
            self.receive(
                old=replace(self.old, balance=1), vector=seal(self.event.call, self.directory, 2, 29)
            )
        with self.assertRaises(Refused):
            self.receive(old=replace(self.old, balance=MAX))
        self.assertEqual(self.old.balance, 0)
        self.assertEqual(self.receive(), Opening(1, 2, 2, 30, 0, word(10), word(1)))

    def test_order_replay_and_domain(self):
        for cursor in (
            self.receive(),
            replace(self.old, root=word(8)),
            replace(self.old, chain=42),
            replace(self.old, registry=3),
        ):
            with self.assertRaises(Refused):
                self.receive(old=cursor)
        for event in (replace(self.event, root=ZERO), replace(self.event, call=packet(label=ZERO))):
            with self.assertRaises(Refused):
                self.receive(event=event)
        with self.assertRaises(Refused):
            self.receive(outgoing=(self.event.call, 30))

    def test_untouched_account_moves_only_cursor(self):
        saved = replace(self.old, account=5, balance=13, version=1)
        self.assertEqual(self.receive(old=saved, vector=b""), replace(saved, root=word(10), anchor=word(1)))

    def test_outgoing_record_must_match(self):
        paid = replace(self.old, balance=30)
        call = packet(label=paid.tag(7))
        event = replace(self.event, call=call)
        for outgoing in (None, (call, 31), (self.event.call, 20)):
            with self.assertRaises(Refused):
                self.receive(old=paid, event=event, outgoing=outgoing)

    def test_cannot_prepare_before_receiving(self):
        with self.assertRaisesRegex(Refused, "invalid payment"):
            issue(None, self.old, 7, None, [1, 2, 3, 4], 3, 20, self.directory)


if __name__ == "__main__":
    main()
