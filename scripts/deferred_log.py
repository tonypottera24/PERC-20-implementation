"""Keep a live account view while delaying prefix proofs. Local synthetic use only."""

from copy import copy
from hashlib import sha256
from itertools import islice

from nacl.secret import SecretBox

from incremental_log import Head, IncrementalWallet
from log_wallet import LIMIT, word
from recursive_log import words


FORMAT = b"PERC20-deferred-v1"
EMPTY = bytes(32)


def extend_stamp(stamp, row):
    # The public prefix omits notice fields. Bind all six replayed words locally.
    return sha256(stamp + b"".join(map(word, row))).digest()


class DeferredWallet:
    """The displayed balance is never a witness. Only a caught-up window can issue."""

    def __init__(self, wallet, directory, curve, prover, stride):
        self._base = IncrementalWallet(wallet, directory, curve, prover, stride)
        self.head = self.saved
        self.cursor = self._base.state.cursors[-1]
        self._stamp = EMPTY

    @property
    def saved(self):
        return self._base.state.head

    @property
    def offset(self):
        return self._base.state.offset

    @property
    def pending_blocks(self):
        """Persistent proofs needed by the next refresh. Zero can still require replay."""
        width = self._base.stride
        target = max(0, (self.head.height - 1) // width - 1)
        return target - self.offset // width

    def observe(self, start, records, end):
        """Read authentic finalized events once, without advancing the proving window."""
        if self.head != start or not start.height <= end.height < LIMIT:
            raise ValueError("unexpected observed range")
        stream = iter(records)
        cursor, stamp = self.cursor, self._stamp
        remaining = end.height - start.height
        while remaining:
            count = min(remaining, self._base.stride)
            batch = list(islice(stream, count))
            if len(batch) != count:
                raise ValueError("missing observations")
            cursor = self._base.wallet.scan_from(
                self._base.directory, batch, self._base.curve, cursor
            )[:3]
            for row in batch:
                stamp = extend_stamp(stamp, row)
            remaining -= count
        sentinel = object()
        if next(stream, sentinel) is not sentinel or cursor[2] != end.prefix:
            raise ValueError("observed events disagree with head")
        self.cursor, self.head, self._stamp = cursor, end, stamp

    def catch_up(self, records):
        """Run between observations in the background, or just before proving."""
        stamp = EMPTY

        def checked():
            nonlocal stamp
            for row in records:
                stamp = extend_stamp(stamp, row)
                yield row

        candidate = copy(self._base)
        stats = candidate.sync(self.saved, checked(), self.head)
        if candidate.state.cursors[-1] != self.cursor or stamp != self._stamp:
            raise ValueError("replay disagrees with observations")
        self._base, self._stamp = candidate, EMPTY
        return stats

    def prove(self, recipient, value, direct, records=None):
        """Replay exactly (saved, head] and generate the usual fresh payment."""
        if (
            not 0 <= value <= self.cursor[0]
            or not 0 <= recipient < self._base.directory.n
        ):
            raise ValueError("invalid recipient or insufficient funds")
        if recipient == self._base.wallet.index:
            raise ValueError("self payment")
        if records is not None:
            self.catch_up(records)
        elif self.saved != self.head:
            raise ValueError("replay required before payment")
        return self._base.prove(recipient, value, direct)

    def seal(self, key):
        """Bind the displayed cursor, pending range and ordinary encrypted window."""
        fields = (*self.head, *self.cursor[:2], *self.saved)
        header = FORMAT + b"".join(map(word, fields)) + self._stamp
        return bytes(SecretBox(key).encrypt(header + self._base.seal(key)))

    def restore(self, key, sealed, expected):
        """The caller independently authenticates the latest observed height and digest."""
        raw = SecretBox(key).decrypt(sealed)
        if not raw.startswith(FORMAT):
            raise ValueError("unexpected deferred state")
        raw = raw[len(FORMAT) :]
        height, prefix, balance, version, h, digest = words(raw[:192], 6)
        stamp = raw[192:224]
        if (
            Head(height, prefix) != expected
            or not h <= height < LIMIT
            or balance >= LIMIT
            or version > height
        ):
            raise ValueError("invalid or stale deferred cursor")
        candidate = copy(self._base)
        candidate.restore(key, raw[224:], Head(h, digest))
        cursor = (balance, version, prefix)
        if h == height and (stamp != EMPTY or candidate.state.cursors[-1] != cursor):
            raise ValueError("inconsistent synchronized cache")
        self._base, self.head, self.cursor, self._stamp = (
            candidate,
            expected,
            cursor,
            stamp,
        )
