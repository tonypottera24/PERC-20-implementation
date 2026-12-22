"""Measure independent viewing work in a checkpoint-free 32-event suffix."""

import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
from time import perf_counter_ns

from benchmark_inbox import write_csv
from benchmark_incremental_log import history, setup
from benchmark_private_log import ms
from log_batch import BatchCurve

N = START = 1024
WIDTH, SUFFIX = 48, 32


def certified_blocks(h, width):
    return max(0, (h - 1) // width - 1)


def cursors(n, h):
    """Plaintext control for the four-hop cycles in benchmark_incremental_log."""
    if h % 4:
        raise ValueError("expected complete cycles")
    for i in range(n):
        if i == 0:
            yield 1, h // 4
        else:
            rounds, extra = divmod(3 * (h // 4), n - 1)
            yield 0, rounds + int(i <= extra)


def measure(out):
    end = START + SUFFIX
    if certified_blocks(end, WIDTH) != certified_blocks(START, WIDTH):
        raise RuntimeError("decoding-only interval would require a checkpoint")
    with TemporaryDirectory(prefix="perc20-view-") as tmp:
        curve = BatchCurve(Path(tmp) / "view")
        wallets, directory = setup(N, curve)
        records, heads = history(wallets, directory, curve, end)
        tail = records[START:]
        rows = []
        for actor, before, after in zip(
            wallets, cursors(N, START), cursors(N, end), strict=True
        ):
            # The fixture supplies a plaintext cursor to isolate viewing work.
            cursor = (*before, heads[START].prefix)
            start = perf_counter_ns()
            result = actor.scan_from(directory, tail, curve, cursor)
            total = ms(start)
            if (
                result[:3] != (*after, heads[end].prefix)
                or sum(result[3]) != after[1] - before[1]
            ):
                raise RuntimeError("wallet disagrees with the independent control")
            rows.append(
                dict(
                    wallet=actor.index,
                    start=START,
                    end=end,
                    balance=after[0],
                    prior_version=before[1],
                    version=after[1],
                    received=sum(result[3]),
                    scan_ms=total,
                )
            )
            if len(rows) % 128 == 0:
                print("scanned", len(rows), flush=True)
        write_csv(out, rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    args = parser.parse_args()
    args.csv.parent.mkdir(parents=True, exist_ok=True)
    measure(args.csv)
