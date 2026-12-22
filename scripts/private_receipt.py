"""Client-side notifications for the overlapping registry. Synthetic wallets only.

The caller supplies an authenticated directory and the next finalized event
in order. A box carries a candidate opening, never authority to post a credit.
"""

from dataclasses import dataclass, replace
from hashlib import blake2s, sha256

from nacl.bindings import crypto_box_SEALBYTES
from nacl.exceptions import CryptoError
from nacl.public import PrivateKey, PublicKey, SealedBox

from private_wallet import MAX, ZERO, Refused, decode, statement

BOX_BYTES = 32 + 8 + crypto_box_SEALBYTES


def word(x):
    return x.to_bytes(32, "big")


def digest(call):
    # The call includes the chain, registry, tag, ordered IDs and proved deltas.
    return sha256(bytes.fromhex(call[2:])).digest()


def binding(call_hash, account):
    return sha256(b"PERC20-RECEIPT-v1" + word(account) + call_hash).digest()


def seal(call, directory, recipient, amount):
    """Emit one box per selected index, in the public order. No recipient header."""
    _, ids, _ = decode(call)
    if recipient not in ids or not 0 <= amount <= MAX:
        raise Refused("invalid receipt")
    call_hash = digest(call)
    result = bytearray()
    for i in ids:
        value = amount if i == recipient else 0
        message = binding(call_hash, i) + value.to_bytes(8, "big")
        result.extend(SealedBox(PublicKey(directory[i])).encrypt(message))
    return bytes(result)


def open_box(call, vector, i, viewing_key):
    _, ids, _ = decode(call)
    if i not in ids or len(vector) != len(ids) * BOX_BYTES:
        raise Refused("missing notice or wrong list")
    start = ids.index(i) * BOX_BYTES
    try:
        msg = SealedBox(PrivateKey(viewing_key)).decrypt(vector[start : start + BOX_BYTES])
    except CryptoError as exc:
        raise Refused("invalid notice") from exc
    if len(msg) != 40 or msg[:32] != binding(digest(call), i):
        raise Refused("notice belongs to another call or account")
    return int.from_bytes(msg[32:], "big")


@dataclass(frozen=True)
class Finalized:
    """Produced by a trusted ordered scan, independently of the notification source."""

    previous: bytes
    root: bytes
    call: str
    rows: bytes  # key and eight live words per row, authenticated at root


@dataclass(frozen=True)
class Opening:
    chain: int
    registry: int
    account: int
    balance: int
    version: int
    root: bytes
    anchor: bytes = ZERO

    def tag(self, secret):
        frame = (
            b"PERC20-SPEND-v01"
            + self.chain.to_bytes(8, "big")
            + self.registry.to_bytes(20, "big")
            + word(secret)
            + self.version.to_bytes(8, "big")
        )
        return b"\0" + blake2s(frame).digest()[:31]

    def sync(self, event, vector, viewing_key, secret, check, *, outgoing=None):
        """Return a new cursor only after all checks. A debit comes from the local winning call."""
        domain, ids, tag = decode(event.call)
        if domain != word(self.chain) + word(self.registry) or tag == ZERO:
            raise Refused("wrong settlement domain or tag")
        if event.previous != self.root or len(event.root) != 32 or event.root == ZERO or tag == self.anchor:
            raise Refused("out of order or repeated settlement")
        updated = replace(self, root=event.root, anchor=tag)
        debit = self.tag(secret) == tag
        if debit != (outgoing is not None):
            raise Refused("missing or unexpected outgoing record")
        if self.account not in ids:
            if debit:
                raise Refused("payer missing from selection")
            return updated

        if debit:
            winner, amount = outgoing
            if winner != event.call or not 0 <= amount <= self.balance or self.version >= MAX:
                raise Refused("invalid outgoing record")
            balance = self.balance - amount
        else:
            amount = open_box(event.call, vector, self.account, viewing_key)
            balance = self.balance + amount
            if balance > MAX:
                raise Refused("balance out of range")
        version = self.version + int(debit)
        _, public = statement(event.call)
        slot = ids.index(self.account)
        start = (3 + 10 * len(ids) + 8 * slot) * 32
        delta = public[start : start + 256]
        row = event.rows[320 * self.account : 320 * (self.account + 1)]
        if len(row) != 320 or row[:64] != public[64 + 64 * slot : 128 + 64 * slot]:
            raise Refused("wrong registry row")
        # Verify the claimed amount, the counter change and both live openings with Noir.
        check(secret, row[:64], delta, row[64:], debit, amount, balance, version)
        return replace(updated, balance=balance, version=version)
