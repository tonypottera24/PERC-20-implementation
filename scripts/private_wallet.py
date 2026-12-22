"""Local PERC-20 outbox. One durable file per chain, registry and payer.

The trusted prover prepares calls locally. Only release() and retry() may
hand bytes to the relay. A local draft has no effect. The cache contains
linkable metadata and executable calldata, and needs private storage.
"""

from contextlib import closing, contextmanager
from hashlib import sha256
from pathlib import Path
import sqlite3

MAX = (1 << 64) - 1
ZERO = bytes(32)
SELECTOR = bytes.fromhex("1defb606")  # settle(bytes32,uint256[],bytes32[],bytes,bytes32[])


class Refused(ValueError):
    """No packet can be released in the requested state."""


class ListChange(Refused):
    """A competing packet would disclose a different list."""


def statement(data):
    """Read canonical settle calldata. Proof validity is checked by the registry."""
    try:
        raw = bytes.fromhex(data.removeprefix("0x"))
    except ValueError as exc:
        raise Refused("invalid hexadecimal calldata") from exc
    if data != "0x" + raw.hex():
        raise Refused("use canonical lowercase transaction data")
    body = raw[4:]
    if raw[:4] != SELECTOR or len(body) < 160 or len(body) % 32:
        raise Refused("expected a settlement call")

    def number(start):
        return int.from_bytes(body[start : start + 32], "big")

    pos = 160
    fields = []
    for slot in range(1, 5):
        if number(32 * slot) != pos or pos + 32 > len(body):
            raise Refused("noncanonical offset")
        count = number(pos)
        pos += 32
        stop = pos + count * (1 if slot == 3 else 32)
        end = (stop + 31) // 32 * 32
        if end > len(body) or any(body[stop:end]):
            raise Refused("invalid call length or padding")
        fields.append(body[pos:stop])
        pos = end
    selection, _, proof, public = fields
    ids = tuple(int.from_bytes(selection[i : i + 32], "big") for i in range(0, len(selection), 32))
    if pos != len(body) or not proof or len(ids) < 2 or tuple(sorted(set(ids))) != ids:
        raise Refused("invalid selection or payload")
    if len(public) != (3 + 18 * len(ids)) * 32:
        raise Refused("wrong statement width")
    return ids, public


def decode(data):
    ids, public = statement(data)
    index = (2 + 10 * len(ids)) * 32
    return public[:64], ids, public[index : index + 32]


class Outbox:
    def __init__(self, path, chain, registry, payer, tag_for):
        self.path = Path(path).resolve()
        self.domain = chain.to_bytes(32, "big") + registry.to_bytes(32, "big")
        self.payer = payer
        self.tag_for = tag_for  # trusted local function of the outgoing version

    def create(self, version):
        """Explicit provisioning at a trusted, previously unused outgoing version."""
        if not 0 <= version <= MAX:
            raise Refused("invalid outgoing version")
        # Exclusive create. Opening an existing or missing wallet must never reset it.
        self.path.touch(mode=0o600, exist_ok=False)
        with self._write() as db:
            db.execute("""CREATE TABLE state(
                id INTEGER PRIMARY KEY CHECK(id=1), domain BLOB NOT NULL, payer TEXT NOT NULL,
                version TEXT NOT NULL, packet TEXT, paused INTEGER NOT NULL)""")
            db.execute("CREATE TABLE pending(digest BLOB PRIMARY KEY, handle TEXT NOT NULL UNIQUE)")
            db.execute(
                "CREATE TABLE last_result(id INTEGER PRIMARY KEY CHECK(id=1), version TEXT, handle TEXT)"
            )
            db.execute(
                "INSERT INTO state VALUES(1,?,?,?,NULL,0)", (self.domain, str(self.payer), str(version))
            )

    @contextmanager
    def _write(self):
        with closing(sqlite3.connect(self.path.as_uri() + "?mode=rw", uri=True)) as db:
            db.execute("PRAGMA synchronous=FULL")
            db.execute("PRAGMA fullfsync=ON")
            db.execute("BEGIN IMMEDIATE")
            with db:
                yield db

    def _load(self, db, version):
        row = db.execute("SELECT domain,payer,version,packet,paused FROM state WHERE id=1").fetchone()
        if row is None or row[:3] != (self.domain, str(self.payer), str(version)) or version >= MAX:
            raise Refused("wrong wallet, stale or exhausted version")
        packet, paused = row[3:]
        if packet is not None:
            self._check(version, packet)
        return packet, paused

    def _check(self, version, data):
        domain, ids, tag = decode(data)
        if domain != self.domain or self.payer not in ids or tag == ZERO or tag != self.tag_for(version):
            raise Refused("wrong domain, payer or tag")
        return ids, tag

    def release(self, version, data, *, handle=None, compete=False):
        """Commit before disclosure, even if the caller crashes before sending.

        Explicit competition (including cancellation) cannot revoke older bytes.
        The relay can execute *any* previously released packet until one settles.
        """
        with self._write() as db:
            cached, paused = self._load(db, version)
            if paused:
                raise Refused("paused")
            if compete != (cached is not None):
                raise Refused("use retry or explicitly opt into competition for an existing packet")
            ids, _ = self._check(version, data)
            if cached is not None and ids != decode(cached)[1]:
                raise ListChange("pinned list")
            digest = sha256(bytes.fromhex(data[2:])).digest()
            if handle is None:
                handle = digest.hex()
            if not isinstance(handle, str) or not handle:
                raise Refused("empty local handle")
            try:
                db.execute("INSERT INTO pending VALUES(?,?)", (digest, handle))
            except sqlite3.IntegrityError as exc:
                raise Refused("duplicate packet or local handle") from exc
            db.execute("UPDATE state SET packet=?", (data,))
        return data

    def retry(self, version):
        with self._write() as db:
            packet, paused = self._load(db, version)
            if paused or packet is None:
                raise Refused("no active packet")
        return packet

    def pause(self, version, paused=True):
        """Stop local retries. This changes neither the pin nor the registry."""
        with self._write() as db:
            packet, _ = self._load(db, version)
            if packet is None:
                raise Refused("nothing pending")
            db.execute("UPDATE state SET paused=?", (int(paused),))

    def advance(self, version, finalized):
        """Match the trusted, finalized (M[T], successful calldata) to a local release.

        The caller must authenticate finality, the contract and the successful
        receipt. None means no confirmation. Keep the pin on any disagreement.
        """
        with self._write() as db:
            packet, _ = self._load(db, version)
            if packet is None:
                raise Refused("nothing pending")
            tag = decode(packet)[2]
            result = finalized(tag)
            if result is None:
                raise Refused("awaiting finality")
            root, winner = result
            if not isinstance(root, bytes) or len(root) != 32 or root == ZERO:
                raise Refused("missing checkpoint")
            self._check(version, winner)
            digest = sha256(bytes.fromhex(winner[2:])).digest()
            match = db.execute("SELECT handle FROM pending WHERE digest=?", (digest,)).fetchone()
            if match is None:
                raise Refused("unrecognized winning packet")
            db.execute("INSERT OR REPLACE INTO last_result VALUES(1,?,?)", (str(version), match[0]))
            db.execute("DELETE FROM pending")
            db.execute("UPDATE state SET version=?,packet=NULL,paused=0", (str(version + 1),))
        return version + 1

    def last_result(self):
        """Return the most recent confirmed (outgoing version, local handle)."""
        with self._write() as db:
            account = db.execute("SELECT domain, payer FROM state WHERE id=1").fetchone()
            if account != (self.domain, str(self.payer)):
                raise Refused("wrong wallet")
            row = db.execute("SELECT version, handle FROM last_result WHERE id=1").fetchone()
            return None if row is None else (int(row[0]), row[1])
