"""Five proof schedules, identical finalized records and one isolated EVM payment per schedule."""

import argparse
from pathlib import Path
from secrets import token_bytes
import tempfile
from time import perf_counter_ns

from benchmark_inbox import write_csv
from benchmark_incremental_log import Probe, STRIDE, history, setup
from benchmark_private_log import FORGE, ROOT, ms, run
from benchmark_private_transfer import local_node
from benchmark_recursive_log import COMPACT, packet, restore_after_probe
from deferred_log import DeferredWallet
from incremental_log import Head
from log_batch import BatchCurve
from log_wallet import Directory, Wallet
from online_trace import require

N = H = 1024
# Spread the extremes across the run. All five arms do the full proof work.
ORDER = (2, 0, None, 4, 1)


def measure(node, path, out):
    run(FORGE, "build", COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
    curve = BatchCurve(path / "view")
    actors, directory = setup(N, curve)
    actors[-1] = Wallet.create(N - 1, 1)
    directory = Directory(
        [*directory.entries[:-1], actors[-1].enroll(curve)],
        directory.chain,
        directory.pool,
    )
    records, heads = history(actors, directory, curve, H)
    probe = Probe(node, path, directory, STRIDE)
    probe.seed(records, heads, H)

    def client():
        return DeferredWallet(actors[-1], directory, curve, probe.prover, STRIDE)

    def read(a, b):
        return (records[i] for i in range(a, b))

    batches, results = [], []
    tag = None
    for lag in ORDER:
        label = "inf" if lag is None else str(lag)
        view = client()
        key = token_bytes(32)
        prior = 0
        observe_ms = background_ms = 0.0
        for a in range(0, H, STRIDE):
            b = min(H, a + STRIDE)
            start = perf_counter_ns()
            view.observe(heads[a], read(a, b), heads[b])
            viewing = ms(start)
            start = perf_counter_ns()
            stats = view.maintain(lag, heads.__getitem__, read)
            maintenance = ms(start)
            prior += stats["blocks"]
            observe_ms += viewing
            background_ms += maintenance
            debt = max(0, (b - 1) // STRIDE - 1)
            expected = debt if lag is None else min(lag, debt)
            require(view.cursor == (1, 0, heads[b].prefix), "displayed cursor")
            require(view.pending_blocks == expected and prior == debt - expected, "lag")
            require(view.offset == prior * STRIDE, "certificate offset")
            batches.append(
                dict(
                    lag=label,
                    height=b,
                    saved=view.saved.height,
                    offset=view.offset,
                    pending=expected,
                    observe_ms=viewing,
                    background_ms=maintenance,
                    **stats,
                )
            )
            print("tick", label, b, view.saved.height, prior, expected, flush=True)
        cache = view.seal(key)
        returning = client()
        returning.restore(key, cache, heads[-1])
        saved = returning.saved.height
        start = perf_counter_ns()
        final = returning.catch_up(read(saved, H))
        replay_ms = ms(start)
        proof, data, w, p = returning.prove(0, 1, probe.prove)
        request = packet(proof, data, H, 0, w, p)
        ready_ms = ms(start)
        require(
            final["blocks"] == view.pending_blocks and returning.offset == 960,
            "return work",
        )
        require(
            returning.saved == heads[-1] and returning.cursor == view.cursor, "replay"
        )
        if tag is None:
            tag = request.record.tag
        require(request.record.tag == tag, "different authorization")
        with restore_after_probe(probe):
            info = probe.deliver(request)
            row = probe.records[-1]
            returning.observe(heads[-1], [row], Head(H + 1, probe.prefix))
            require(returning.cursor == (0, 1, probe.prefix), "outgoing update")
            require(
                actors[0].scan(directory, [row], curve)[3] == [1], "recipient opening"
            )
        result = dict(
            lag=label,
            accounts=N,
            stride=STRIDE,
            history=H,
            saved=saved,
            background_blocks=prior,
            replayed=H - saved,
            due=final["blocks"],
            observe_ms=round(observe_ms, 3),
            background_ms=round(background_ms, 3),
            replay_ms=replay_ms,
            ready_ms=ready_ms,
            cache_bytes=len(cache),
            **info,
        )
        results.append(result)
        write_csv(out / "batches.csv", batches)
        write_csv(out / "payments.csv", results)
        print("settled", result, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(prefix="perc20-lag-") as tmp, local_node() as node:
        measure(node, Path(tmp), args.out)


if __name__ == "__main__":
    main()
