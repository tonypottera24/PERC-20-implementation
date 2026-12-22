"""Recompute Table 4 and the recursive-session checks using only the standard library."""

import argparse
import csv
from math import isfinite
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parents[1] / "benchmarks/private-log"


def check(ok, message):
    if not ok:
        raise ValueError(message)


def load(path, name, size):
    with (path / name).open(newline="") as stream:
        rows = list(csv.DictReader(stream))
    check(len(rows) == size, name + " row count")
    return rows


def check_cohort(rows, az):
    check(len(rows) == 256 and len(az) == 16, "history coverage")
    total = idle = proving = 0
    for h in range(1, 17):
        a, b = (3, 4) if h % 2 else (4, 3)
        entry = az[h - 1]
        check(
            tuple(int(entry[k]) for k in ("height", "payer", "recipient")) == (h, a, b)
            and int(entry["gas"]) > 0,
            "AZ history",
        )
        for i, r in enumerate(rows[(h - 1) * 16 : h * 16]):
            check(
                tuple(int(r[k]) for k in ("height", "payer", "recipient", "wallet"))
                == (h, a, b, i),
                "log history",
            )
            amount = [100, 100, 5, 5 - h % 2, 5 + h % 2][i] if i < 5 else 5
            version = (h + 1) // 2 if i == 3 else h // 2 if i == 4 else 0
            check(
                (int(r["balance"]), int(r["version"])) == (amount, version),
                "wallet state",
            )
            check(int(r["offset"]) == max(0, (h - 1) // 4 - 1) * 4, "retained prefix")
            checkpoint = h in (9, 13)
            check(int(r["blocks"]) == int(checkpoint), "checkpoint boundary")
            sync, w, p = (float(r[k]) for k in ("sync_ms", "witness_ms", "prove_ms"))
            check(
                isfinite(sync)
                and sync > 0
                and w >= 0
                and p >= 0
                and w + p <= sync + 0.002,
                "update timer",
            )
            check((p > 0) == checkpoint and (w > 0) == checkpoint, "checkpoint timer")
            if i == a:
                check(int(r["gas"]) > 0 and float(r["ready_ms"]) > 0, "missing payment")
            else:
                check(not r["gas"] and not r["ready_ms"], "extra payment")
            total += sync
            if i not in (a, b):
                idle += sync
            proving += p
    return total / 1000, idle / 1000, proving / 1000


def check_paired(rows):
    check(len(rows) == 12, "paired coverage")
    for idx, r in enumerate(rows):
        world, step = divmod(idx, 6)
        expected = (
            world,
            step,
            (2, 0, 1, 0, 3, 4)[step],
            (1, 0, 0, 0, 2, 3)[step],
            (8, 8, 8, 8, 12, 12)[step],
            (16, 16, 16, 16, 18, 19)[step],
            (1, 1, 0, 0, 1, 1)[step],
            (17, 18, 18, 18, 19, 20)[step],
        )
        keys = (
            "world",
            "step",
            "handle",
            "label",
            "saved",
            "reference",
            "accepted",
            "head",
        )
        check(tuple(int(r[k]) for k in keys) == expected, "paired metadata")
        check(
            r["exposed"] == {2: "[(14, 0)]", 5: "[(15, 2)]"}.get(step, "[]"),
            "notice mismatch",
        )
        check(
            0 < int(r["proof_bytes"]) < int(r["call_bytes"]) and int(r["gas"]) > 0,
            "paired receipt",
        )
        check(
            all(r[k] == rows[step][k] for k in ("proof_bytes", "call_bytes")),
            "paired sizes",
        )


def check_pairs(rows):
    expected = {(t, s, i) for t in range(1, 6) for s in ("AZ", "Log") for i in range(2)}
    keys = ("accounts", "history", "recipient", "amount")
    for r in rows:
        t, s, i = int(r["trial"]), r["system"], int(r["payer"])
        check((t, s, i) in expected, "missing or duplicate pair")
        expected.remove((t, s, i))
        check(int(r["position"]) == int((s == "AZ") == (t % 2 == 0)), "trial order")
        check(tuple(int(r[k]) for k in keys) == (16, 16, 2, 40), "workload")
        check(
            0 < int(r["proof_bytes"]) < int(r["calldata_bytes"]) and int(r["gas"]) > 0,
            "receipt",
        )
        check(
            isfinite(float(r["ready_ms"])) and float(r["ready_ms"]) > 0, "packet timer"
        )
    check(not expected, "missing pair")
    medians = {}
    for i in range(2):
        for s in ("AZ", "Log"):
            values = [r for r in rows if int(r["payer"]) == i and r["system"] == s]
            medians[i, s] = tuple(
                median(float(r[k]) for r in values)
                for k in ("gas", "proof_bytes", "calldata_bytes", "ready_ms")
            )
    return medians


def check_population(rows):
    check(len(rows) == 1024, "population coverage")
    times = []
    for i, r in enumerate(rows):
        check(
            (int(r["wallet"]), int(r["start"]), int(r["end"])) == (i, 1024, 1056),
            "population interval",
        )
        before = 256 if i == 0 else int(i <= 768)
        after = 264 if i == 0 else int(i <= 792)
        check(
            (
                int(r["prior_version"]),
                int(r["version"]),
                int(r["received"]),
                int(r["balance"]),
            )
            == (before, after, after - before, int(i == 0)),
            "population opening",
        )
        x = float(r["scan_ms"])
        check(isfinite(x) and x > 0, "viewing time")
        times.append(x)
    return sum(times) / 1000, median(times)


def report(path):
    total, idle, proving = check_cohort(
        load(path, "cohort.csv", 256), load(path, "az-history.csv", 16)
    )
    print(
        f"Synchronization (s) {total:.2f}, nonparticipants {idle:.2f}, prefix proving {proving:.2f}"
    )
    check_paired(load(path, "paired-recursive.csv", 12))
    print("Matched both recursive projections over six deliveries each")
    medians = check_pairs(load(path, "az-log.csv", 20))
    for (i, s), (gas, proof, call, ms) in medians.items():
        print(f"{'AB'[i]} {s} {gas:,.0f} {proof:,.0f} {call:,.0f} {ms / 1000:.2f}")
    for i in range(2):
        print(
            f"Gas reduction for {'AB'[i]} {100 * (1 - medians[i, 'Log'][0] / medians[i, 'AZ'][0]):.2f}%"
        )
    aggregate, typical = check_population(load(path, "population.csv", 1024))
    print(f"Viewing across 1,024 wallets {aggregate:.2f} s, median {typical:.2f} ms")
    print(
        "Calculated checkpoints across 1,024 synchronized wallets at h=1024, w=48",
        1024 * max(0, (1024 - 1) // 48 - 1),
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", nargs="?", type=Path, default=ROOT)
    report(parser.parse_args().path)
