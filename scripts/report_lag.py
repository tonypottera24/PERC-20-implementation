"""Recompute the bounded-lag study from the two archived CSV files, without a prover."""

import argparse
from decimal import Decimal
from pathlib import Path

from report_online import ROOT, check, load

HEIGHTS = (*range(48, 1024, 48), 1024)
LIMITS = ("0", "1", "2", "4", "inf")
ORDER = ("2", "0", "inf", "4", "1")


def time(row, field):
    value = Decimal(row[field])
    check(value.is_finite() and value >= 0, "invalid " + field)
    return value / 1000


def fields(row, keys):
    return tuple(int(row[k]) for k in keys.split())


def count(h):
    # Compute from the rotation events rather than the wallet's division formula.
    return len(range(97, h + 1, 48))


def check_arm(payment, batches):
    lag = payment["lag"]
    check(lag in LIMITS and len(batches) == len(HEIGHTS), "profile or coverage")
    bound = None if lag == "inf" else int(lag)
    saved = built = 0
    view = background = Decimal(0)
    for b, h in zip(batches, HEIGHTS, strict=True):
        saved = max(saved, h - 48 * bound) if bound is not None else 0
        next_count = count(saved)
        due = count(h) - next_count
        step = next_count - built
        check(
            b["lag"] == lag
            and fields(b, "height saved offset pending blocks")
            == (h, saved, 48 * next_count, due, step),
            "maintenance state at height " + str(h),
        )
        if bound is not None:
            check(h - saved <= 48 * bound and due <= bound, "lag bound")
        scan = time(b, "observe_ms")
        update = time(b, "background_ms")
        witness, proof = time(b, "witness_ms"), time(b, "prove_ms")
        check(
            scan > 0 and witness + proof <= update + Decimal("0.000002"),
            "batch timings",
        )
        check((witness > 0) == (proof > 0) == (step > 0), "unexpected proof")
        built = next_count
        view += scan
        background += update
    check(fields(payment, "accounts stride history") == (1024, 48, 1024), "profile")
    check(
        fields(payment, "saved background_blocks replayed due")
        == (saved, built, 1024 - saved, 20 - built),
        "wrong work split",
    )
    check(
        fields(payment, "reference accepted head proof_bytes call_bytes")
        == (1024, 1, 1025, 10688, 11172)
        and int(payment["gas"]) > 0
        and int(payment["cache_bytes"]) > 0,
        "isolated EVM settlement",
    )
    replay, ready = time(payment, "replay_ms"), time(payment, "ready_ms")
    check(
        view == time(payment, "observe_ms")
        and background == time(payment, "background_ms")
        and ready > replay
        and (saved == 1024 or replay > 0),
        "timer accounting",
    )
    prior = view + background
    return dict(
        lag=lag,
        view=view,
        background=background,
        prior=prior,
        built=built,
        gap=1024 - saved,
        due=20 - built,
        replay=replay,
        ready=ready,
        total=prior + ready,
    )


def report(folder):
    draws = load(folder, "payments.csv", len(ORDER))
    events = load(folder, "batches.csv", len(ORDER) * len(HEIGHTS))
    check(tuple(row["lag"] for row in draws) == ORDER, "run order")
    results = {}
    for j, row in enumerate(draws):
        start = j * len(HEIGHTS)
        results[row["lag"]] = check_arm(row, events[start : start + len(HEIGHTS)])
    return [results[label] for label in LIMITS]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?", default=ROOT / "lag")
    result = report(parser.parse_args().folder)
    print(
        "L  View(s)  Maintenance(s)  Prior(s)  Built  Gap  Due  Replay(s)  Ready(s)  Total(s)"
    )
    for r in result:
        print(
            (
                "{lag:>3} {view:>6.2f} {background:>15.2f} {prior:>9.2f} "
                "{built:>6} {gap:>4} {due:>4} {replay:>10.2f} {ready:>9.2f} {total:>9.2f}"
            ).format(**r)
        )


if __name__ == "__main__":
    main()
