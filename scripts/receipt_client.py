"""Local client for the PERC-20 receipt benchmark. Uses a trusted, isolated Anvil chain."""

from functools import lru_cache
from secrets import randbelow
import shutil
import subprocess
from time import perf_counter_ns

from benchmark_inbox import ADAPTER, cast
from benchmark_overlap import SETTLE, array, encode, frontier, numbers, sig, tree
from benchmark_zether import timed_raw_proof
from generate_window_fixtures import SCALAR_ORDER, MASK
from private_receipt import Finalized, seal, word
from private_wallet import Outbox, Refused, ZERO, decode
from test_private_transfer import CHAIN, POOL, NARGO, PROJECT, run


def elapsed(start):
    return round((perf_counter_ns() - start) / 1e6, 3)


def fresh():
    return 1 + randbelow(SCALAR_ORDER - 1)


def limbs(value):
    return [str(value & MASK), str(value >> 128)]


def fields(data):
    return ["0x" + data[i : i + 32].hex() for i in range(0, len(data), 32)]


def inputs(file, **args):
    file.write_text("".join(f"{k} = {str(v).lower()}\n" for k, v in args.items()))


def local_program(path, entry, width):
    """Compile a separate local entry point from the same opening functions as the verifier."""
    path.mkdir()
    shutil.copy(PROJECT / "Nargo.toml", path)
    shutil.copytree(PROJECT / "src", path / "src")
    (path / "src/size.nr").write_text(f"pub(crate) global N: u32 = {width};\n")
    main = path / "src/main.nr"
    helpers, marker, _ = main.read_text().partition("fn main(")
    if not marker:
        raise RuntimeError("missing payment entry point")
    main.write_text(helpers.replace("mod mode;", "") + entry)
    run(NARGO, "compile", "--silence-warnings", cwd=path, stdout=subprocess.DEVNULL)


class Checker:
    def __init__(self, path):
        self.path = path
        local_program(path, (PROJECT / "receipt.nr").read_text(), 4)

    def __call__(self, secret, key, delta, live, debit, value, balance, version):
        inputs(
            self.path / "Prover.toml",
            secret=limbs(secret),
            key=fields(key),
            delta=fields(delta),
            live=fields(live),
            debit=debit,
            value=value,
            balance=balance,
            version=version,
        )
        try:
            run(
                NARGO,
                "execute",
                "--silence-warnings",
                cwd=self.path,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
            )
        except subprocess.CalledProcessError as exc:
            if "Assertion failed" in exc.stderr or "Failed constraint" in exc.stderr:
                raise Refused("opening check failed") from None
            raise


@lru_cache(None)
def settled_topic():
    return cast("keccak", "Settled(bytes32,bytes32)")


def confirm(node, txid, keys):
    """One transaction per block, mined = final for this local experiment only.

    Read every row at a common block, so the wallet never queries for its own
    index alone. Keep registered keys from the authenticated enrollment.
    """
    receipt = node.call("eth_getTransactionReceipt", txid)
    tx = node.call("eth_getTransactionByHash", txid)
    if not receipt or not tx or int(receipt["status"], 16) != 1 or tx["to"] != ADAPTER:
        raise Refused("no successful registry transaction")
    height = receipt["blockNumber"]
    block = node.call("eth_getBlockByNumber", height, False)
    if (
        block["hash"] != receipt["blockHash"]
        or tx["blockHash"] != block["hash"]
        or block["transactions"] != [txid]
        or receipt["transactionHash"] != txid
        or int(node.call("eth_chainId"), 16) != CHAIN
    ):
        raise Refused("expected one canonical local transaction")
    domain, _, tag = decode(tx["input"])
    if domain != word(CHAIN) + word(POOL) or tag == ZERO:
        raise Refused("unexpected statement")

    def get(method, index, number=height):
        data = sig(method) + index.hex()
        return bytes.fromhex(node.call("eth_call", {"to": ADAPTER, "data": data}, number)[2:])

    previous = get("tree(uint256)", word(1), hex(int(height, 16) - 1))
    root = get("checkpoint(bytes32)", tag)
    logs = receipt["logs"]
    if (
        len(logs) != 1
        or logs[0]["address"] != ADAPTER
        or logs[0]["topics"] != [settled_topic(), "0x" + tag.hex()]
        or logs[0]["data"] != "0x" + root.hex()
        or root == ZERO
        or get("tree(uint256)", word(1)) != root
    ):
        raise Refused("receipt does not match the checkpoint")
    rows = b"".join(key + get("live(uint256)", word(i)) for i, key in enumerate(keys))
    if len(rows) != 320 * len(keys) or tree(rows)[1] != root:
        raise Refused("inconsistent registry data")
    return Finalized(previous, root, tx["input"], rows)


def _draft(project, wallet, secret, rows, ids, receiver, amount, *, cancel=False):
    """Only the payer's two openings enter a witness. All other rows are public."""
    if not (amount == 0 if cancel else 0 < amount <= wallet.balance) or receiver == wallet.account:
        raise Refused("invalid payment")
    nodes = tree(rows)
    if nodes[1] != wallet.root:
        raise Refused("unsynchronized cursor")
    selected = [rows[320 * i : 320 * (i + 1)] for i in ids]
    inputs(
        project / "pay.toml",
        chain=wallet.chain,
        pool=wallet.registry,
        keys=[fields(row[:64]) for row in selected],
        snapshot=[fields(row[64:]) for row in selected],
        payer=ids.index(wallet.account),
        payee=ids.index(receiver),
        secret=limbs(secret),
        balance=wallet.balance,
        version=wallet.version,
        amount=amount,
        coins=[[limbs(fresh()), limbs(fresh())] for _ in ids],
    )
    proof, public, prepare, prove = timed_raw_proof(project, "pay")
    data = encode(
        SETTLE, wallet.anchor, numbers(ids), array(frontier(nodes, ids)), (proof, len(proof)), array(public)
    )
    return data, prepare, prove


def issue(project, wallet, secret, rows, ids, receiver, amount, directory, *, cancel=False):
    """Pin a locally prepared call in the durable outbox before release."""
    data, prepare, prove = _draft(project, wallet, secret, rows, ids, receiver, amount, cancel=cancel)
    box = Outbox(
        project / "outbox.sqlite", wallet.chain, wallet.registry, wallet.account, lambda _: wallet.tag(secret)
    )
    box.create(wallet.version)
    start = perf_counter_ns()
    notices = seal(data, directory, receiver, amount)
    cost = elapsed(start)
    return dict(
        call=box.release(wallet.version, data),
        notices=notices.hex(),
        witness_ms=round(prepare, 3),
        prove_ms=round(prove, 3),
        seal_ms=cost,
    )


def clean_prover(compiled, path):
    """Copy public source, compiled circuit and VK only, even if another prover ran earlier."""
    (path / "target/evm").mkdir(parents=True)
    shutil.copytree(compiled / "src", path / "src")
    for file in ("Nargo.toml", "target/perc20_private_transfer.json", "target/evm/vk"):
        shutil.copy(compiled / file, path / file)
    return path
