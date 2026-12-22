"""Local scale study with synthetic history, real prefix proofs and measured EVM settlements."""

import argparse
import json
from pathlib import Path
import resource
import secrets
import subprocess
import sys
import tempfile
from time import perf_counter_ns

from benchmark_inbox import ADAPTER, DEPLOYER, cast, write_csv
from benchmark_overlap import read, send, sig
from benchmark_private_log import FORGE, ROOT, Trial, compile_profile, ms, run
from benchmark_private_transfer import local_node
from benchmark_recursive_log import COMPACT, packet, restore_after_probe
from incremental_log import IncrementalWallet, Head
from log_batch import BatchCurve
from log_wallet import (
    Directory,
    Entry,
    LIMIT,
    Record,
    Wallet,
    commitment,
    digest,
    fresh,
    word,
)
from recursive_log import Prover, compile_family, verifier
from test_private_transfer import CHAIN, POOL

HEIGHTS = (16, 64, 256, 1024)
SIZES = (8, 256, 1024)
STRIDE = 48


def setup(n, curve):
    wallets = [Wallet.create(i, int(i == 0)) for i in range(n)]
    points = curve.many([w.viewing for w in wallets])
    entries = [
        Entry(digest(1, w.spend, w.initial), q)
        for w, q in zip(wallets, points, strict=True)
    ]
    return wallets, Directory(entries, CHAIN, POOL)


def history(wallets, directory, curve, count):
    """One unit cycles from account zero through three other members and back."""
    n = directory.n
    route = [
        0 if j % 4 == 0 else 1 + (j - j // 4 - 1) % (n - 1) for j in range(count + 1)
    ]
    coins = [fresh() for _ in range(count)]
    public = curve.many(coins)
    shared = curve.many(coins, [directory.entries[i].view for i in route[1:]])
    balances = [w.initial for w in wallets]
    versions = [0] * n
    records, heads, tags = [], [Head(0, 0)], set()
    for j, (a, b) in enumerate(zip(route, route[1:])):
        if balances[a] != 1 or a == b:
            raise RuntimeError("invalid fixture transfer")
        key = wallets[a].key(directory)
        tag = digest(6, key, versions[a])
        if not tag or tag in tags:
            raise RuntimeError("expected unique fixture tags")
        tags.add(tag)
        credit = commitment(
            directory.entries[b].leaf, digest(10, *shared[j], size=32), 1
        )
        row = Record(
            tag,
            credit,
            1 ^ (digest(7, key, credit) % LIMIT),
            *public[j],
            1 ^ (digest(11, *shared[j], size=32) % LIMIT),
        )
        records.append(row)
        heads.append(Head(j + 1, row.extend(heads[-1].prefix)))
        balances[a] -= 1
        balances[b] += 1
        versions[a] += 1
    return records, heads


class Probe:
    prove = Trial.prove
    deliver = Trial.deliver

    def __init__(self, node, path, directory, stride):
        self.project = path / "direct"
        self.node = node
        self.records, self.prefix = [], 0
        self.topic = cast(
            "keccak",
            "Appended(uint256,bytes32,bytes32,uint64,bytes32,bytes32,uint64,bytes32)",
        )
        self.relay = node.call("eth_accounts")[1]
        short, self.direct = compile_profile(self.project, directory.n, stride)
        self.sizes = compile_family(path, self.project)
        long = verifier(path)
        self.prover = Prover(path)
        backends = [
            send(node, "0x" + code.hex(), DEPLOYER, deploy=True)["contractAddress"]
            for code in (short, long)
        ]
        contract = COMPACT + ":PERC20RecursiveLog"
        location = node.deploy(
            contract, *backends, "0x" + word(directory.root).hex(), str(stride)
        )
        node.call(
            "anvil_setCode", ADAPTER, node.call("eth_getCode", location, "latest")
        )
        layout = run(
            FORGE,
            "inspect",
            contract,
            "storageLayout",
            "--json",
            "--out",
            path / "layout",
            "--cache-path",
            path / "layout-cache",
            cwd=ROOT,
            stdout=subprocess.PIPE,
        )
        self.slots = {
            x["label"]: int(x["slot"]) for x in json.loads(layout.stdout)["storage"]
        }

    def seed(self, records, heads, h):
        # Test-only fixture for a fresh local Anvil chain. Prefix construction
        # is outside the timings. No historical transaction gas is inferred.
        def put(slot, value):
            self.node.call(
                "anvil_setStorageAt", ADAPTER, slot, "0x" + word(value).hex()
            )

        def location(label, index):
            return self.node.call(
                "web3_sha3", "0x" + (word(index) + word(self.slots[label])).hex()
            )

        for j in range(len(self.records), h):
            put(location("prefix", j + 1), heads[j + 1].prefix)
            put(location("spent", records[j].tag), 1)
        put(hex(self.slots["height"]), h)
        self.records, self.prefix = records[:h], heads[h].prefix
        on_chain = self.node.call(
            "eth_call", {"to": ADAPTER, "data": sig("height()")}, "latest"
        )
        if (
            int(on_chain, 16) != h
            or read(self.node, "prefix(uint256)", word(h)) != word(self.prefix)
            or read(self.node, "spent(bytes32)", word(records[h - 1].tag)) != word(1)
        ):
            raise RuntimeError("incorrect synthetic history")


def retained_size(state):
    """Reachable Python heap of the private window only. Deduplicate shared objects."""
    seen = set()

    def count(x):
        if id(x) in seen:
            return 0
        seen.add(id(x))
        total = sys.getsizeof(x)
        if isinstance(x, (tuple, list)):
            total += sum(count(y) for y in x)
        elif isinstance(x, dict):
            total += sum(count(k) + count(v) for k, v in x.items())
        elif hasattr(x, "__dict__"):
            total += count(vars(x))
        return total

    return count(state)


def run_profile(n, heights, stride, out):
    with (
        tempfile.TemporaryDirectory(prefix="perc20-sync-") as tmp,
        local_node() as node,
    ):
        path = Path(tmp)
        curve = BatchCurve(path / "view")
        wallets, directory = setup(n, curve)
        probe = Probe(node, path, directory, stride)
        records, heads = history(wallets, directory, curve, heights[-1])
        print("profile", n, stride, probe.sizes, flush=True)
        key = secrets.token_bytes(32)

        def opened():
            return IncrementalWallet(wallets[0], directory, curve, probe.prover, stride)

        wallet = opened()
        rows = []
        total_sync = total_prove = total_witness = 0.0
        total_blocks = 0
        for h in heights:
            probe.seed(records, heads, h)
            a = wallet.state.head.height
            start = perf_counter_ns()
            stats = wallet.sync(heads[a], iter(records[a : h - 1]), heads[h - 1])
            total_sync += ms(start)
            total_prove += stats["prove_ms"]
            total_witness += stats["witness_ms"]
            total_blocks += stats["blocks"]
            location = path / "wallet.sealed"
            wallet.save(location, key)
            recovered = opened()
            start = perf_counter_ns()
            recovered.restore(key, location.read_bytes(), heads[h - 1])
            restore_ms = ms(start)
            if wallet.state != recovered.state:
                raise RuntimeError("restored state mismatch")
            wallet = recovered
            start = perf_counter_ns()
            delta = wallet.sync(heads[h - 1], iter([records[h - 1]]), heads[h])
            last_ms = ms(start)
            total_sync += last_ms
            total_prove += delta["prove_ms"]
            total_witness += delta["witness_ms"]
            total_blocks += delta["blocks"]
            start = perf_counter_ns()
            full = wallets[0].scan(directory, records[:h], curve)
            full_ms = ms(start)
            state = wallet.state
            if not (
                state.cursors[-1] == full[:3] == (1, h // 4, heads[h].prefix)
                and list(state.cursors) == full[5][state.offset :]
                and list(state.amounts) == full[3][state.offset :]
                and list(state.salts) == full[4][state.offset :]
                and total_blocks == max(0, (h - 1) // stride - 1)
            ):
                raise RuntimeError("incremental replay differs from full history")
            sealed = wallet.save(location, key)
            start = perf_counter_ns()
            proof, data, w, p = wallet.prove(n - 1, 1, probe.prove)
            elapsed = ms(start)
            request = packet(proof, data, h, last_ms, w, p)
            with restore_after_probe(probe):
                receipt = probe.deliver(request)
                if read(node, "spent(bytes32)", word(request.record.tag)) != word(1):
                    raise RuntimeError("spend was not recorded")
                check = opened()
                check.restore(key, location.read_bytes(), heads[h])
                check.sync(heads[h], [request.record], Head(h + 1, probe.prefix))
                if check.state.cursors[-1][:2] != (0, h // 4 + 1):
                    raise RuntimeError("incorrect outgoing payment")
                payee = wallets[-1]
                incoming = payee.scan(directory, [request.record], curve)
                if incoming[3] != [1]:
                    raise RuntimeError("recipient could not open credited value")
            child = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
            rows.append(
                dict(
                    accounts=n,
                    stride=stride,
                    history=h,
                    retained=len(state.rows),
                    blocks=total_blocks,
                    resumed=state.offset,
                    delta_blocks=delta["blocks"],
                    full_scan_ms=full_ms,
                    one_event_ms=last_ms,
                    restore_ms=restore_ms,
                    cumulative_sync_ms=round(total_sync, 3),
                    cumulative_witness_ms=round(total_witness, 3),
                    cumulative_prove_ms=round(total_prove, 3),
                    payment_witness_ms=w,
                    payment_prove_ms=p,
                    payment_wall_ms=elapsed,
                    window_bytes=retained_size(state),
                    sealed_bytes=sealed,
                    child_peak_kib=child // 1024 if sys.platform == "darwin" else child,
                    **receipt,
                )
            )
            write_csv(out / f"scale-{n}.csv", rows)
            print(
                "settled",
                n,
                h,
                total_blocks,
                receipt["gas"],
                elapsed,
                total_sync,
                flush=True,
            )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--accounts", type=int, choices=SIZES)
    parser.add_argument("--max-height", type=int, choices=HEIGHTS, default=1024)
    parser.add_argument("--stride", type=int, default=STRIDE)
    opts = parser.parse_args()
    opts.out.mkdir(parents=True, exist_ok=True)
    if opts.accounts is None:
        for n in SIZES:
            subprocess.run(
                [
                    sys.executable,
                    __file__,
                    str(opts.out),
                    "--accounts",
                    str(n),
                    "--max-height",
                    str(opts.max_height),
                    "--stride",
                    str(opts.stride),
                ],
                check=True,
            )
    else:
        run(FORGE, "build", COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
        run_profile(
            opts.accounts,
            [h for h in HEIGHTS if h <= opts.max_height],
            opts.stride,
            opts.out,
        )


if __name__ == "__main__":
    main()
