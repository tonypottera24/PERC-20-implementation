"""A shared, fully settled history for the online wallet experiments."""

from time import perf_counter_ns

from benchmark_incremental_log import Probe
from benchmark_inbox import write_csv
from benchmark_private_log import FORGE, ROOT, ms, run
from benchmark_recursive_log import COMPACT, packet
from incremental_log import Head, IncrementalWallet
from log_batch import BatchCurve
from log_wallet import Directory, Wallet
from test_private_transfer import CHAIN, POOL

N, W, H = 16, 4, 16
FUNDS = [100, 100] + [5] * (N - 2)


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


class Trace:
    def __init__(self, node, path):
        run(FORGE, "build", COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
        self.curve = BatchCurve(path / "view")
        self.actors = [Wallet.create(i, b) for i, b in enumerate(FUNDS)]
        self.directory = Directory(
            [w.enroll(self.curve) for w in self.actors], CHAIN, POOL
        )
        self.probe = Probe(node, path, self.directory, W)
        self.clients = [self.client(i) for i in range(N)]

    def client(self, i):
        return IncrementalWallet(
            self.actors[i], self.directory, self.curve, self.probe.prover, W
        )

    def draft(self, payer, payee, amount):
        wallet = self.clients[payer]
        h = wallet.state.head.height
        start = perf_counter_ns()
        proof, data, w, p = wallet.prove(payee, amount, self.probe.prove)
        req = packet(proof, data, h, 0, w, p)
        return req, ms(start)

    def check(self, balances, versions):
        for i, actor in enumerate(self.actors):
            scan = actor.scan(self.directory, self.probe.records, self.curve)
            require(
                scan[:3] == (balances[i], versions[i], self.probe.prefix),
                "scan mismatch",
            )

    def history(self, out):
        """Time each local update separately, including all checkpoint work."""
        balances = FUNDS.copy()
        versions = [0] * N
        rows = []
        for h in range(1, H + 1):
            a, b = (3, 4) if h % 2 else (4, 3)
            req, ready = self.draft(a, b, 1)
            detail = self.probe.deliver(req)
            balances[a] -= 1
            balances[b] += 1
            versions[a] += 1
            end = Head(h, self.probe.prefix)
            for i, wallet in enumerate(self.clients):
                start = perf_counter_ns()
                stats = wallet.sync(wallet.state.head, [self.probe.records[-1]], end)
                elapsed = ms(start)
                require(
                    wallet.state.cursors[-1] == (balances[i], versions[i], end.prefix),
                    "cursor mismatch",
                )
                require(stats["blocks"] == int(h in (9, 13)), "unexpected checkpoint")
                rows.append(
                    dict(
                        height=h,
                        wallet=i,
                        payer=a,
                        recipient=b,
                        balance=balances[i],
                        version=versions[i],
                        offset=wallet.state.offset,
                        blocks=stats["blocks"],
                        sync_ms=elapsed,
                        **stats_timings(stats),
                        ready_ms=ready if i == a else "",
                        gas=detail["gas"] if i == a else "",
                    )
                )
            print("history", h, detail["gas"], flush=True)
            write_csv(out / "cohort.csv", rows)
        require(balances == FUNDS, "history must restore opening funds")
        self.check(balances, versions)


def stats_timings(stats):
    return {k: stats[k] for k in ("witness_ms", "prove_ms")}
