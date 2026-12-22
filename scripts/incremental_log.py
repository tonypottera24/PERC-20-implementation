"""Bounded wallet state for the recursive log. Local synthetic experiments only."""

from dataclasses import dataclass, replace
from hashlib import sha256
from itertools import islice
import os
from pathlib import Path
import tempfile
from typing import NamedTuple

from nacl.secret import SecretBox
from log_wallet import LIMIT, Record, digest, word
from recursive_log import Checkpoint, words

FORMAT = b"PERC20-stream-v1"


class Head(NamedTuple):
    height: int
    prefix: int


@dataclass(frozen=True, repr=False)
class Window:
    checkpoint: Checkpoint | None
    rows: tuple
    amounts: tuple
    salts: tuple
    cursors: tuple

    @property
    def offset(self):
        return self.checkpoint.height if self.checkpoint else 0

    @property
    def head(self):
        return Head(self.offset + len(self.rows), self.cursors[-1][2])


class IncrementalWallet:
    """Own one prefix proof and at most two strides of decoded records."""

    def __init__(self, wallet, directory, curve, prover, stride):
        if stride < 1 or not 0 <= wallet.index < directory.n:
            raise ValueError("invalid profile")
        if wallet.enroll(curve) != directory.entries[wallet.index]:
            raise ValueError("wallet enrollment mismatch")
        self.wallet, self.directory, self.curve = wallet, directory, curve
        self.prover, self.stride = prover, stride
        self.domain = (directory.chain, directory.pool, directory.root)
        context = (*self.domain, wallet.index, stride, *prover.base, *prover.step)
        self.binding = sha256(FORMAT + b"".join(map(word, context))).digest()
        self.state = Window(None, (), (), (), ((wallet.initial, 0, 0),))

    def _parts(self, state, recipient, value):
        return self.wallet.assemble(
            self.directory,
            state.rows,
            recipient,
            value,
            self.stride,
            state.offset,
            list(state.amounts),
            list(state.salts),
            state.cursors,
        )

    def sync(self, start, records, end):
        """Stream an authenticated, finalized suffix. Commit only after the final head matches."""
        s = self.state
        if s.head != start or not start.height <= end.height < LIMIT:
            raise ValueError("unexpected starting position or end height")
        stream = iter(records)
        width = self.stride
        blocks = 0
        witness = proving = 0.0
        while s.head.height < end.height:
            count = min(width, end.height - s.head.height)
            batch = list(islice(stream, count))
            if len(batch) != count:
                raise ValueError("incomplete event stream")
            _, _, _, amounts, salts, cursors = self.wallet.scan_from(
                self.directory, batch, self.curve, s.cursors[-1]
            )
            if len(s.rows) + count > 2 * width:
                # The oldest block has a full successor. Keep that successor
                # private and reprove it with a new blind on every issuance.
                parts, _ = self._parts(s, (self.wallet.index + 1) % self.directory.n, 0)
                checkpoint, w, p = self.prover.extend(parts[0], s.checkpoint)
                blocks += 1
                witness += w
                proving += p
                s = Window(
                    checkpoint,
                    s.rows[width:],
                    s.amounts[width:],
                    s.salts[width:],
                    s.cursors[width:],
                )
            s = replace(
                s,
                rows=s.rows + tuple(batch),
                amounts=s.amounts + tuple(amounts),
                salts=s.salts + tuple(salts),
                cursors=s.cursors + tuple(cursors[1:]),
            )
        complete = object()
        if next(stream, complete) is not complete or s.head != end:
            raise ValueError("unexpected finalized head or surplus event")
        self.state = s
        return dict(
            blocks=blocks, witness_ms=round(witness, 3), prove_ms=round(proving, 3)
        )

    def prepare(self, recipient, value):
        """No log or curve access. The final two blocks use fresh issuance randomness."""
        parts, tag = self._parts(self.state, recipient, value)
        return parts, tag, self.state.checkpoint

    def prove(self, recipient, value, direct):
        parts, tag, previous = self.prepare(recipient, value)
        if len(parts) == 1:
            if previous is not None:
                raise RuntimeError("direct proof requires genesis")
            proof, data, w, elapsed = direct(parts[0])
            pi = words(data, 15)
            if any(pi[j] for j in (3, 5, 7, 8)):
                raise RuntimeError("nonzero direct boundary")
            data = b"".join(map(word, pi[:3] + [pi[4], pi[6]] + pi[9:]))
        else:
            if len(parts) != 2:
                raise RuntimeError("unbounded window")
            latest, w1, p1 = self.prover.extend(parts[0], previous)
            proof, data, w2, p2 = self.prover.finish(parts[1], latest)
            w, elapsed = w1 + w2, p1 + p2
        if words(data, 11)[:6] != [*self.domain, *self.state.head, tag]:
            raise RuntimeError("unexpected payment statement")
        return proof, data, round(w, 3), round(elapsed, 3)

    def seal(self, key):
        """The caller supplies an independent local SecretBox key kept outside the cache."""
        s = self.state
        fields = [s.offset, *s.cursors[0]]
        if s.checkpoint:
            fields.extend([s.checkpoint.link, s.checkpoint.blind, *s.checkpoint.proof])
        for row, amount, salt in zip(s.rows, s.amounts, s.salts, strict=True):
            fields.extend((*row, amount, salt))
        payload = self.binding + b"".join(map(word, fields))
        return bytes(SecretBox(key).encrypt(payload))

    def restore(self, key, sealed, expected):
        """Use an independently authenticated saved head. No secret scalar is stored here."""
        payload = SecretBox(key).decrypt(sealed)
        if payload[:32] != self.binding or len(payload) < 160:
            raise ValueError("different account, domain or circuit family")
        fields = words(payload[32:], len(payload) // 32 - 1)
        offset, balance, version, prefix = fields[:4]
        if offset % self.stride or not 0 <= expected.height < LIMIT:
            raise ValueError("invalid position")
        checkpoint = None
        if offset:
            if len(fields) < 464:
                raise ValueError("missing certificate")
            link, blind = fields[4:6]
            leaf = self.directory.entries[self.wallet.index].leaf
            if not link or link != digest(
                12, digest(13, leaf, blind), balance * LIMIT + version
            ):
                raise ValueError("inconsistent boundary")
            checkpoint = Checkpoint(
                self.domain,
                self.wallet.index,
                offset,
                prefix,
                link,
                blind,
                fields[6:464],
            )
            fields = fields[464:]
        else:
            if (balance, version, prefix) != (self.wallet.initial, 0, 0):
                raise ValueError("unexpected initial cursor")
            fields = fields[4:]
        count = expected.height - offset
        if (
            not (0 <= count <= 2 * self.stride)
            or (offset and count <= self.stride)
            or len(fields) != 8 * count
        ):
            raise ValueError("unexpected checkpoint height or length")
        rows, amounts, salts, cursors = [], [], [], [(balance, version, prefix)]
        for j in range(0, len(fields), 8):
            row = Record(*fields[j : j + 6])
            amount, salt = fields[j + 6 : j + 8]
            cursors.append(
                self.wallet.apply_opening(
                    self.directory, cursors[-1], row, amount, salt
                )
            )
            rows.append(row)
            amounts.append(amount)
            salts.append(salt)
        s = Window(
            checkpoint, tuple(rows), tuple(amounts), tuple(salts), tuple(cursors)
        )
        if s.head != expected:
            raise ValueError("stale or different history")
        self.state = s

    def save(self, path, key):
        path = Path(path)
        sealed = self.seal(key)
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
            try:
                tmp.write(sealed)
                tmp.flush()
                os.fsync(tmp.fileno())
                tmp.close()
                os.replace(tmp.name, path)
            finally:
                Path(tmp.name).unlink(missing_ok=True)
        return len(sealed)
