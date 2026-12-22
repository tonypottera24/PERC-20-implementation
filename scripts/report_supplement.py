"""Rebuild PERC-20 supplementary tables S1--S4 from archived CSV files."""

import argparse
import csv
from decimal import Decimal
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parents[1] / "benchmarks"
WIDTHS = (4, 8, 16, 32, 64, 128)


def rows(file, n):
    with file.open(newline="", encoding="utf-8") as handle:
        data = list(csv.DictReader(handle))
    if len(data) != n:
        raise ValueError(f"Expected {n} rows in {file}, got {len(data)}")
    return data


def require(ok, label):
    if not ok:
        raise ValueError(label)


def select(data, **fields):
    return [r for r in data if all(r[k] == str(v) for k, v in fields.items())]


def value(row, column):
    return f"{int(row[column]):,}"


def groups(root):
    data = rows(root / "private-transfer/receipts.csv", 69)
    yield "Group size", "4", "8", "16"
    first, forward, held = [], [], []
    for m in WIDTHS[:3]:
        for target, order, index, name in (
            (first, "forward", 0, "first"),
            (forward, "forward", 1, "forward"),
            (held, "delayed", 8, "first"),
        ):
            (receipt,) = select(
                data, members=m, scenario=order, tx_index=index, fixture=name, success=1
            )
            target.append(receipt)
    for name, sample, field in (
        ("Proof bytes", first, "proof_bytes"),
        ("Calldata bytes", first, "calldata_bytes"),
        ("First", first, "gas"),
        ("Forward", forward, "gas"),
        ("Held", held, "gas"),
    ):
        yield name, *(value(r, field) for r in sample)


def overlap(root):
    data = rows(root / "overlap/receipts.csv", 88)
    yield "m", "First", "Peak", "Bytes", "Seconds"
    for m in WIDTHS:
        sample = select(data, mixed=0, preallocate=1, width=m, registry=2 * m)
        (first,) = select(sample, scenario="interleaved", index=0, payment="first")
        require(len(sample) == 11, f"Schedule coverage at m={m}")
        times = {}
        for r in sample:
            t = Decimal(r["prove_verify_s"])
            require(times.setdefault(r["payment"], t) == t, "Proof timing changed")
        require(len(times) == 5, f"Expected five distinct packets at m={m}")
        peak = max(int(r["gas"]) for r in sample)
        yield (
            str(m),
            value(first, "gas"),
            f"{peak:,}",
            value(first, "calldata_bytes"),
            f"{median(times.values()):.3f}",
        )


def recipient(root):
    data = rows(root / "receipt/trials.csv", 30)
    yield "m", "Scan", "Update", "Prove", "Ready", "Gas"
    for m in WIDTHS:
        sample = select(data, width=m, registry=2 * m)
        require(
            len(sample) == len({r["trial"] for r in sample}) == 5,
            f"Expected five trials at m={m}",
        )
        for r in sample:
            require(
                int(r["second_block"]) == int(r["first_block"]) + 1
                and int(r["notice_bytes"]) == 88 * m
                and (r["final_a"], r["final_b"], r["final_c"]) == ("70", "10", "20"),
                f"Unexpected recipient trace at m={m}",
            )
        fields = ("confirm_ms", "update_ms", "prove_ms", "ready_ms", "second_gas")
        yield str(m), *(f"{median(Decimal(r[c]) for r in sample):,.0f}" for c in fields)


def window(root):
    yield "Capacity", "Passing", "Cells", "First", "Steady", "Execution", "Fresh"
    for k in (0, 1, 4, 8, 16):
        folder = root / "2026-12-01-macos-m5-window" / f"k{k}"
        probes = rows(folder / "window_survival.csv", 32)
        slots = rows(folder / "history_storage.csv", 66)
        gas = rows(folder / "operation_gas.csv", 33)
        counts = {}
        for row in slots:
            cell = (row["account"], int(row["index"]))
            require(cell not in counts, "Duplicate commitment cell")
            counts[cell] = int(row["commitment"], 16) != 0
        accounts = {a for a, _ in counts}
        require(len(accounts) == 2, "Expected two accounts")
        (occupied,) = {sum(counts[a, j] for j in range(33)) for a in accounts}
        passed = sum(int(r["accepted"]) for r in probes)
        by_name = {r["operation"]: r for r in gas}
        steady = [by_name[f"window/credit_{i}"] for i in range(17, 33)]
        yield (
            f"K = {k}" if k else "Unbounded",
            f"{passed}/32",
            str(occupied),
            value(by_name["window/credit_01"], "transaction_gas"),
            f"{median(int(r['transaction_gas']) for r in steady):,.0f}",
            f"{median(int(r['execution_gas']) for r in steady):,.0f}",
            value(by_name["window/spend_32"], "transaction_gas"),
        )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", nargs="?", type=Path, default=ROOT)
    root = parser.parse_args().root
    for index, report in enumerate((groups, overlap, recipient, window), 1):
        print(f"Table S{index}")
        for row in report(root):
            print("  ".join(row))
        print()


if __name__ == "__main__":
    main()
