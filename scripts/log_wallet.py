"""One account opening and an append-only public payment log. Synthetic use only."""

from dataclasses import dataclass
from hashlib import blake2s, sha256
import re
import secrets
import shutil
import subprocess
from typing import NamedTuple

from generate_window_fixtures import MASK, NARGO, ROOT, SCALAR_ORDER, run

SOURCE = ROOT / "noir/private_log"
LIMIT = 1 << 64


def word(x):
    return x.to_bytes(32, "big")


def inputs(path, values):
    def encode(x):
        if isinstance(x, list):
            return "[" + ", ".join(map(encode, x)) + "]"
        if isinstance(x, bool):
            return str(x).lower()
        return f'"{x}"'

    path.write_text("".join(f"{k} = {encode(v)}\n" for k, v in values.items()))


def fresh():
    return secrets.randbelow(SCALAR_ORDER - 1) + 1


def limbs(x):
    return [x & MASK, x >> 128]


def digest(domain, a, b, size=31):
    data = bytes([domain]) + a.to_bytes(size, "big") + b.to_bytes(size, "big")
    return int.from_bytes(blake2s(data).digest()[:31], "big")


class Curve:
    """Run the same Grumpkin library as the circuit in a temporary workspace."""

    def __init__(self, path):
        self.path = path
        shutil.copytree(SOURCE / "src", path / "src")
        shutil.copy(SOURCE / "Nargo.toml", path)
        main = path / "src/main.nr"
        helper = (
            main.read_text().split("fn main(")[0] + (SOURCE / "view.nr").read_text()
        )
        main.write_text(helper.replace("use size::{CAP, DEPTH};", "use size::DEPTH;"))
        run(NARGO, "compile", "--silence-warnings", cwd=path, stdout=subprocess.DEVNULL)

    def multiply(self, secret, point=None):
        inputs(
            self.path / "Prover.toml",
            dict(
                secret=limbs(secret), point=list(point or (0, 0)), enroll=point is None
            ),
        )
        proc = run(
            NARGO,
            "execute",
            "--silence-warnings",
            cwd=self.path,
            stdout=subprocess.PIPE,
        )
        x, y = (
            int(v, 0)
            for v in proc.stdout.splitlines()
            if re.fullmatch(r"0x[\da-fA-F]+|\d+", v)
        )
        return x, y


@dataclass(frozen=True)
class Entry:
    commit: int
    view: tuple

    @property
    def leaf(self):
        return digest(2, self.commit, digest(3, *self.view, size=32))


class Directory:
    def __init__(self, entries, chain, pool):
        self.entries = entries
        self.n = n = len(entries)
        self.chain = chain
        self.pool = pool
        if n < 2 or n & (n - 1) or len(set(e.view for e in entries)) != n:
            raise ValueError("need a complete directory of distinct viewing keys")
        self.nodes = [0] * n + [e.leaf for e in entries]
        for i in reversed(range(1, n)):
            self.nodes[i] = digest(4, self.nodes[2 * i], self.nodes[2 * i + 1])
        self.root = self.nodes[1]

    def path(self, i):
        if not 0 <= i < self.n:
            raise ValueError("invalid account")
        pos = self.n + i
        result = []
        while pos > 1:
            result.append(self.nodes[pos ^ 1])
            pos //= 2
        return result


class Record(NamedTuple):
    tag: int
    credit: int
    debit: int
    rx: int
    ry: int
    notice: int

    def extend(self, previous):
        data = (
            word(previous)
            + word(self.tag)
            + word(self.credit)
            + self.debit.to_bytes(8, "big")
        )
        return int.from_bytes(sha256(data).digest()[:31], "big")


def commitment(leaf, salt, amount):
    return digest(8, leaf, digest(9, salt, amount))


@dataclass(frozen=True)
class Wallet:
    index: int
    initial: int
    spend: int
    viewing: int

    @classmethod
    def create(cls, index, initial):
        return cls(index, initial, secrets.randbelow(2**248 - 1) + 1, fresh())

    def enroll(self, curve):
        return Entry(digest(1, self.spend, self.initial), curve.multiply(self.viewing))

    def key(self, directory):
        return digest(5, self.spend, (directory.chain << 160) + directory.pool)

    def apply_opening(self, directory, cursor, row, value, salt):
        """Advance from one trusted local opening without repeating key agreement."""
        balance, version, prefix = cursor
        key = self.key(directory)
        if row.tag == digest(6, key, version):
            balance -= row.debit ^ (digest(7, key, row.credit) % LIMIT)
            version += 1
        if not 0 <= balance < LIMIT:
            raise ValueError("invalid local debit")
        if (
            value
            and commitment(directory.entries[self.index].leaf, salt, value)
            != row.credit
        ):
            raise ValueError("invalid local credit")
        balance += value
        if not 0 <= balance < LIMIT:
            raise ValueError("invalid local opening")
        return balance, version, row.extend(prefix)

    def scan_from(self, directory, records, curve, cursor):
        """Decode only a supplied suffix. The caller authenticates both ends."""
        leaf = directory.entries[self.index].leaf
        if not isinstance(records, (tuple, list)):
            records = list(records)
        points = [(r.rx, r.ry) for r in records]
        shared = (
            curve.many([self.viewing] * len(points), points)
            if hasattr(curve, "many")
            else [curve.multiply(self.viewing, q) for q in points]
        )
        amounts, salts, cursors = [], [], [cursor]
        for row, z in zip(records, shared, strict=True):
            salt = digest(10, *z, size=32)
            value = row.notice ^ (digest(11, *z, size=32) % LIMIT)
            if commitment(leaf, salt, value) != row.credit:
                salt, value = 0, 0
            cursor = self.apply_opening(directory, cursor, row, value, salt)
            amounts.append(value)
            salts.append(salt)
            cursors.append(cursor)
        return *cursor, amounts, salts, cursors

    def scan(self, directory, records, curve):
        """Use only this wallet's secrets and finalized public records."""
        return self.scan_from(directory, records, curve, (self.initial, 0, 0))

    def prepare(self, directory, records, curve, payee, amount, cap):
        _, _, _, amounts, salts, cursors = self.scan(directory, records, curve)
        return self.assemble(
            directory, records, payee, amount, cap, 0, amounts, salts, cursors
        )

    def assemble(
        self, directory, records, payee, amount, cap, offset, amounts, salts, cursors
    ):
        """Construct witnesses from already authenticated cursor and opening arrays."""
        if (
            not 0 <= amount < LIMIT
            or not 0 <= payee < directory.n
            or self.index == payee
        ):
            raise ValueError("invalid payment")
        balance, version, _ = cursors[-1]
        if amount > balance or cap < 1:
            raise ValueError("insufficient funds or invalid segment width")
        target = directory.entries[payee]
        leaf = directory.entries[self.index].leaf
        before = old_blind = 0
        segments = []
        for start in range(0, max(1, len(records)), cap):
            end = min(start + cap, len(records))
            chunk = records[start:end]
            pad = [0] * (cap - len(chunk))
            carried, count, prior = cursors[start]
            funds, counter, prefix = cursors[end]
            last = end == len(records)
            new_blind = 0 if last else secrets.randbelow(2**248 - 1) + 1
            after = (
                0
                if last
                else digest(12, digest(13, leaf, new_blind), funds * LIMIT + counter)
            )
            if not last and not after:
                raise ValueError("reserved continuation value")
            segments.append(
                dict(
                    chain=directory.chain,
                    pool=directory.pool,
                    registry=directory.root,
                    start=offset + start,
                    height=offset + end,
                    prior=prior,
                    prefix=prefix,
                    before=before,
                    after=after,
                    old_blind=old_blind,
                    new_blind=new_blind,
                    carried=carried,
                    count=count,
                    payer=self.index,
                    payee=payee,
                    sender_path=directory.path(self.index),
                    recipient_path=directory.path(payee),
                    initial=self.initial,
                    secret=self.spend,
                    sender_view=list(directory.entries[self.index].view),
                    receiver_view=list(target.view),
                    receiver_commit=target.commit,
                    tags=[r.tag for r in chunk] + pad,
                    credits=[r.credit for r in chunk] + pad,
                    debits=[r.debit for r in chunk] + pad,
                    amounts=amounts[start:end] + pad,
                    salts=salts[start:end] + pad,
                    amount=amount if last else 0,
                    ephemeral=limbs(fresh()),
                )
            )
            old_blind, before = new_blind, after
        return segments, digest(6, self.key(directory), version)
