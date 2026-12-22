"""Check all paired traces and reproduce the wallet comparison without a prover."""

import argparse
import csv
from decimal import Decimal
from pathlib import Path
import re
from statistics import median

DATA = (
    Path(__file__).resolve().parents[1] / "benchmarks/private-log/matched-wallets.csv"
)
ARMS = ("list4", "list128", "log")
READ = ("payer_read_ms", "recipient_read_ms")
SYNC = ("payer_sync_ms", "recipient_sync_ms")


def validate(rows):
    """A second accounting of the positions, calls and ledger, independent of the prover."""
    if len(rows) != 90 or len({row["txid"] for row in rows}) != 90:
        raise ValueError("expected 90 distinct successful settlements")
    for trial in range(1, 4):
        for j, arm in enumerate(ARMS):
            subset = [x for x in rows if x["arm"] == arm and int(x["trial"]) == trial]
            if len(subset) != 10:
                raise ValueError("incomplete arm")
            height = int(subset[0]["block"])
            width = {"list4": 4, "list128": 128, "log": 0}[arm]
            balances, versions = [1, 0], [0, 0]
            for h, x in enumerate(subset):
                i = h % 2
                balances[i] -= 1
                balances[1 - i] += 1
                versions[i] += 1
                fields = dict(
                    reference=h,
                    block=height + h,
                    position=(j - trial + 1) % 3 + 1,
                    payer=i,
                    recipient=1 - i,
                    amount=1,
                    accounts=256,
                    width=width,
                    stride=0 if width else 4,
                    checkpoints=2 if not width and h == 8 else 0,
                    notice_bytes=88 * width,
                    a=balances[0],
                    b=balances[1],
                    va=versions[0],
                    vb=versions[1],
                )
                for key, value in fields.items():
                    if int(x[key]) != value:
                        raise ValueError(f"{arm} trial {trial} reference {h}: {key}")
                if (
                    not re.fullmatch("0x[0-9a-f]{64}", x["txid"])
                    or not 21000 < int(x["gas"]) <= 2**24
                ):
                    raise ValueError("invalid receipt fields")
                if not width and int(x["call_bytes"]) != (10020 if h <= 4 else 10788):
                    raise ValueError("incorrect log packet length")
                if width and int(x["call_bytes"]) != {4: 11396, 128: 88164}[width]:
                    raise ValueError("inconsistent list packet length")
                t = {k: Decimal(v) for k, v in x.items() if k.endswith("_ms")}
                if any(not value.is_finite() or value <= 0 for value in t.values()):
                    raise ValueError("invalid elapsed time")
                if t["witness_ms"] + t["prove_ms"] > t["prepare_ms"]:
                    raise ValueError("proof time exceeds preparation")
                if t["total_ms"] != sum(t[k] for k in ("prepare_ms", *READ, *SYNC)):
                    raise ValueError("wallet total does not match component times")


def totals(rows):
    def add(*keys):
        return sum(Decimal(x[k]) for x in rows for k in keys)

    return dict(
        prepare_s=add("prepare_ms") / 1000,
        read_s=add(*READ) / 1000,
        sync_s=add(*SYNC) / 1000,
        total_s=add("total_ms") / 1000,
        payer_s=add("prepare_ms", "payer_read_ms", "payer_sync_ms") / 1000,
        recipient_s=add("recipient_read_ms", "recipient_sync_ms") / 1000,
        gas=add("gas"),
        calldata=add("call_bytes"),
        notices=add("notice_bytes"),
        first_five_s=add_half(rows[:5]),
        last_five_s=add_half(rows[5:]),
    )


def add_half(rows):
    return sum(Decimal(row["total_ms"]) for row in rows) / 1000


def report(rows):
    validate(rows)
    for arm in ARMS:
        runs = [
            totals([x for x in rows if x["arm"] == arm and int(x["trial"]) == j])
            for j in range(1, 4)
        ]
        yield arm, {key: median(r[key] for r in runs) for key in runs[0]}, runs


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path, nargs="?", default=DATA)
    with parser.parse_args().csv.open(newline="") as stream:
        measurements = list(csv.DictReader(stream))
    for name, result, runs in report(measurements):
        print(name)
        for field, value in result.items():
            print(f"  {field:14s} {value}   ({', '.join(str(r[field]) for r in runs)})")
