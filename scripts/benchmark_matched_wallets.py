"""Measure matched list and log transfers on isolated local Cancun chains."""

import argparse
from dataclasses import dataclass
from pathlib import Path
import tempfile
from time import perf_counter_ns

from nacl.public import PrivateKey

from benchmark_inbox import ADAPTER, write_csv
from benchmark_incremental_log import Probe, setup
from benchmark_overlap import CONTRACT, install, send, sig, tree
from benchmark_private_transfer import local_node
from benchmark_receipt import enroll, verifier
from benchmark_recursive_log import COMPACT, packet
from benchmark_zether import setup_noir
from incremental_log import Head, IncrementalWallet
from log_batch import BatchCurve
from log_wallet import Record, word
from private_receipt import Opening, seal
from private_wallet import decode
from receipt_client import Checker, _draft, confirm, elapsed, fresh
from recursive_log import words
from test_private_transfer import CHAIN, FORGE, POOL, ROOT, run

N, WIDTHS, STRIDE, PAYMENTS = 256, (4, 128), 4, 10
ARMS = ("list4", "list128", "log")


@dataclass(frozen=True)
class Payment:
    call: str
    notices: bytes
    witness_ms: float
    prove_ms: float


def expected(h):
    """Balances and outgoing versions after h alternating one-unit payments."""
    return ((1 - h % 2, (h + 1) // 2), (h % 2, h // 2))


class Lists:
    def __init__(self, node, path):
        self.node = node
        self.secrets = [fresh() for _ in range(N)]
        self.views = [PrivateKey.generate() for _ in range(N)]
        self.directory = [bytes(k.public_key) for k in self.views]
        self.genesis = enroll(path / "enroll", self.secrets, [1] + [0] * (N - 1))
        self.keys = [self.genesis[j : j + 64] for j in range(0, 320 * N, 320)]
        self.check = Checker(path / "check")
        self.projects = {m: setup_noir(path, m, {}) for m in WIDTHS}
        out = {m: verifier(self.projects[m], m) for m in WIDTHS}
        install(node, WIDTHS, self.genesis, True, verifier_dir=out.__getitem__)

    def reset(self, arm):
        self.ids = list(range(int(arm.removeprefix("list"))))
        self.rows = [self.genesis] * 2
        root = tree(self.genesis)[1]
        self.wallets = [Opening(CHAIN, POOL, i, 1 - i, 0, root) for i in (0, 1)]

    def prepare(self, i):
        # A single authorized call per version in this closed, sequential trial.
        # Stop at the in-memory packet on both arms, before any durable outbox.
        call, witness, prove = _draft(
            self.projects[len(self.ids)],
            self.wallets[i],
            self.secrets[i],
            self.rows[i],
            self.ids,
            1 - i,
            1,
        )
        return Payment(call, seal(call, self.directory, 1 - i, 1), witness, prove)

    def read(self, txid, h):
        return confirm(self.node, txid, self.keys)

    def apply(self, i, event, payment, payer):
        if event.call != payment.call or decode(event.call)[1] != tuple(self.ids):
            raise RuntimeError("unexpected list call")
        self.wallets[i] = self.wallets[i].sync(
            event,
            payment.notices,
            bytes(self.views[i]),
            self.secrets[i],
            self.check,
            outgoing=(payment.call, 1) if i == payer else None,
        )
        self.rows[i] = event.rows
        return 0

    def state(self):
        if self.wallets[0].root != self.wallets[1].root:
            raise RuntimeError("disagreeing list roots")
        return tuple((w.balance, w.version) for w in self.wallets)


class Log:
    def __init__(self, node, path):
        self.node = node
        self.curve = BatchCurve(path / "view")
        self.actors, self.directory = setup(N, self.curve)
        self.probe = Probe(node, path, self.directory, STRIDE)

    def reset(self, arm):
        self.wallets = [
            IncrementalWallet(w, self.directory, self.curve, self.probe.prover, STRIDE)
            for w in self.actors[:2]
        ]

    def prepare(self, i):
        payer = self.wallets[i]
        proof, data, w, p = payer.prove(1 - i, 1, self.probe.prove)
        req = packet(proof, data, payer.state.head.height, 0, w, p)
        return Payment(req.call, b"", w, p)

    def read(self, txid, h):
        node = self.node
        receipt = node.call("eth_getTransactionReceipt", txid)
        tx = node.call("eth_getTransactionByHash", txid)
        height = receipt["blockNumber"]
        block = node.call("eth_getBlockByNumber", height, False)
        if (
            tx["to"] != ADAPTER
            or int(receipt["status"], 16) != 1
            or receipt["transactionHash"] != txid
            or block["transactions"] != [txid]
            or tx["blockHash"] != block["hash"]
            or receipt["blockHash"] != block["hash"]
            or int(node.call("eth_chainId"), 16) != CHAIN
        ):
            raise RuntimeError("unexpected log receipt")
        (event,) = receipt["logs"]
        if event["address"] != ADAPTER or event["topics"] != [
            self.probe.topic,
            "0x" + word(h).hex(),
        ]:
            raise RuntimeError("unexpected log event")
        data = words(bytes.fromhex(event["data"][2:]), 7)
        digest = node.call(
            "eth_call",
            {"to": ADAPTER, "data": sig("prefix(uint256)") + word(h).hex()},
            height,
        )
        top = node.call("eth_call", {"to": ADAPTER, "data": sig("height()")}, height)
        if int(top, 16) != h or int(digest, 16) != data[-1]:
            raise RuntimeError("unexpected log head")
        return tx["input"], Record(*data[:6]), Head(h, data[-1])

    def apply(self, i, event, payment, payer):
        call, row, end = event
        if call != payment.call:
            raise RuntimeError("unexpected log call")
        wallet = self.wallets[i]
        return wallet.sync(wallet.state.head, [row], end)["blocks"]

    def state(self):
        if self.wallets[0].state.head != self.wallets[1].state.head:
            raise RuntimeError("disagreeing log heads")
        return tuple(w.state.cursors[-1][:2] for w in self.wallets)


def trace(system, arm, trial, position):
    system.reset(arm)
    relay = system.node.call("eth_accounts")[1]
    if system.state() != expected(0):
        raise RuntimeError("unexpected genesis")
    last_block = int(system.node.call("eth_blockNumber"), 16)
    for h in range(1, PAYMENTS + 1):
        payer = (h - 1) % 2
        start = perf_counter_ns()
        payment = system.prepare(payer)
        prepare = elapsed(start)
        receipt = send(system.node, payment.call, relay)
        block = int(receipt["blockNumber"], 16)
        if block != last_block + 1:
            raise RuntimeError("expected consecutive local blocks")
        last_block = block
        reads, updates, checkpoints = [], [], 0
        for i in (payer, 1 - payer):
            start = perf_counter_ns()
            event = system.read(receipt["transactionHash"], h)
            reads.append(elapsed(start))
            start = perf_counter_ns()
            checkpoints += system.apply(i, event, payment, payer)
            updates.append(elapsed(start))
        (a, va), (b, vb) = system.state()
        if ((a, va), (b, vb)) != expected(h):
            raise RuntimeError("unexpected balance or outgoing version")
        if checkpoints != (2 if arm == "log" and h == 2 * STRIDE + 1 else 0):
            raise RuntimeError("unexpected checkpoint count")
        gas = int(receipt["gasUsed"], 16)
        total = round(prepare + sum(reads) + sum(updates), 3)
        print("paid", trial, arm, h, total, gas, flush=True)
        yield dict(
            trial=trial,
            position=position,
            arm=arm,
            accounts=N,
            width=len(system.ids) if arm != "log" else 0,
            stride=STRIDE if arm == "log" else 0,
            reference=h - 1,
            payer=payer,
            recipient=1 - payer,
            amount=1,
            block=block,
            txid=receipt["transactionHash"],
            gas=gas,
            call_bytes=(len(payment.call) - 2) // 2,
            notice_bytes=len(payment.notices),
            witness_ms=round(payment.witness_ms, 3),
            prove_ms=round(payment.prove_ms, 3),
            prepare_ms=prepare,
            payer_read_ms=reads[0],
            recipient_read_ms=reads[1],
            payer_sync_ms=updates[0],
            recipient_sync_ms=updates[1],
            checkpoints=checkpoints,
            total_ms=total,
            a=a,
            va=va,
            b=b,
            vb=vb,
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    args = parser.parse_args()
    args.csv.parent.mkdir(parents=True, exist_ok=True)
    run(FORGE, "build", CONTRACT, COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
    with (
        tempfile.TemporaryDirectory(prefix="perc20-matched-wallets-") as tmp,
        local_node() as registry,
        local_node() as log,
    ):
        path = Path(tmp)
        lists = Lists(registry, path)
        journal = Log(log, path)
        results = []
        # One complete warm-up per arm. Rotate the measured order so that
        # each implementation runs first, second and last exactly once.
        for trial in range(4):
            k = max(0, trial - 1)
            order = ARMS[k:] + ARMS[:k]
            for pos, arm in enumerate(order, 1):
                system = journal if arm == "log" else lists
                with system.node.checkpoint():
                    rows = list(trace(system, arm, trial, pos))
                if trial:
                    results.extend(rows)
                    write_csv(args.csv, results)


if __name__ == "__main__":
    main()
