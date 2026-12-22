"""Time one previously inactive wallet through a long, synthetic log and a live payment."""

import argparse
from pathlib import Path
from secrets import token_bytes
import tempfile
from time import perf_counter_ns

from benchmark_inbox import write_csv
from benchmark_incremental_log import Probe, STRIDE, history, setup
from benchmark_private_log import FORGE, ROOT, ms, run
from benchmark_private_transfer import local_node
from benchmark_recursive_log import COMPACT, packet
from deferred_log import DeferredWallet
from incremental_log import Head
from log_batch import BatchCurve
from log_wallet import Directory, Wallet
from online_trace import require


def measure(node, path, out):
    n = h = 1024
    run(FORGE, "build", COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
    curve = BatchCurve(path / "view")
    actors, directory = setup(n, curve)
    # The cycle visits at most index 768. Give a separate, unused payer one unit.
    actors[-1] = Wallet.create(n - 1, 1)
    directory = Directory(
        [*directory.entries[:-1], actors[-1].enroll(curve)],
        directory.chain,
        directory.pool,
    )
    records, heads = history(actors, directory, curve, h)
    probe = Probe(node, path, directory, STRIDE)
    probe.seed(records, heads, h)

    def client():
        return DeferredWallet(actors[-1], directory, curve, probe.prover, STRIDE)

    view = client()
    start = perf_counter_ns()
    view.observe(heads[0], iter(records), heads[h])
    observe_ms = ms(start)
    require(view.saved == heads[0] and view.cursor == (1, 0, heads[h].prefix), "view")
    print("view", observe_ms, flush=True)
    key = token_bytes(32)
    cache = view.seal(key)
    wallet = client()
    wallet.restore(key, cache, heads[h])
    start = perf_counter_ns()
    stats = wallet.catch_up(iter(records))
    catch_ms = ms(start)
    proof, data, w, p = wallet.prove(0, 1, probe.prove)
    request = packet(proof, data, h, 0, w, p)
    ready_ms = ms(start)
    require(wallet.offset == 960 and stats["blocks"] == 20, "prefix work")
    require(wallet.saved == heads[h], "replayed height")
    info = probe.deliver(request)
    row = probe.records[-1]
    wallet.observe(heads[h], [row], Head(h + 1, probe.prefix))
    require(wallet.cursor == (0, 1, probe.prefix), "final payer state")
    require(actors[0].scan(directory, [row], curve)[3] == [1], "missing credit")
    result = dict(
        accounts=n,
        stride=STRIDE,
        history=h,
        payer=n - 1,
        observe_ms=observe_ms,
        cache_bytes=len(cache),
        catch_ms=catch_ms,
        ready_ms=ready_ms,
        offset=wallet.offset,
        **stats,
        **info,
    )
    write_csv(out / "long.csv", [result])
    print("settled", result, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    with (
        tempfile.TemporaryDirectory(prefix="perc20-return-") as tmp,
        local_node() as node,
    ):
        measure(node, Path(tmp), args.out)


if __name__ == "__main__":
    main()
