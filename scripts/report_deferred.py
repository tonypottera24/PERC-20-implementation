"""Check the deferred wallet experiments and reconstruct the numbers in Section 6.7."""

import argparse
from math import isfinite
from pathlib import Path
from statistics import median

from report_online import ROOT, check, load


def numbers(row, fields):
    return tuple(int(row[key]) for key in fields.split())


def timing(row, field, active=True):
    value = float(row[field])
    check(isfinite(value) and (value > 0 if active else value == 0), field)
    return value / 1000


def cohort(folder):
    eager = load(folder, "cohort.csv", 16 * 16)
    views = load(folder, "views.csv", 16 * 15)
    idle = [i for i in range(16) if i not in (3, 4)]
    active_cost = idle_cost = deferred_cost = 0
    accounts = dict.fromkeys(("eager", "background", "deferred"), 0.0)
    for j, r in enumerate(eager):
        h, i = j // 16 + 1, j % 16
        a, b = (3, 4) if h % 2 else (4, 3)
        money = [100, 100, 5, 5 - h % 2, 5 + h % 2][i] if i < 5 else 5
        count = (h + 1) // 2 if i == 3 else h // 2 if i == 4 else 0
        block = h in (9, 13)
        check(
            numbers(r, "height wallet payer recipient balance version offset blocks")
            == (h, i, a, b, money, count, max(0, (h - 1) // 4 - 1) * 4, int(block)),
            "eager history",
        )
        if i == a:
            check(int(r["gas"]) > 0 and timing(r, "ready_ms") > 0, "settled payment")
        else:
            check(not r["gas"] and not r["ready_ms"], "extra settlement")
        sync = timing(r, "sync_ms")
        work = timing(r, "witness_ms", block) + timing(r, "prove_ms", block)
        check(work <= sync + 0.000002, "prefix timing")
        if i in idle:
            idle_cost += sync
        else:
            active_cost += sync
        if i == 0:
            accounts["eager"] += sync
    for j, r in enumerate(views):
        h, i = j // 15 + 1, (idle + [0])[j % 15]
        control = j % 15 == 14
        mode = "background" if control else "deferred"
        advanced = control and h >= 12
        block = control and h == 12
        check(r["mode"] == mode, "view mode")
        check(
            numbers(r, "height wallet balance version saved offset blocks")
            == (
                h,
                i,
                100 if i < 2 else 5,
                0,
                12 if advanced else 0,
                4 if advanced else 0,
                int(block),
            ),
            "observed state",
        )
        observed = timing(r, "observe_ms") + timing(r, "background_ms", block)
        if not control:
            deferred_cost += observed
        if i == 0:
            accounts[mode] += observed
    eager_total, mixed = active_cost + idle_cost, active_cost + deferred_cost
    print(f"Two active wallets {active_cost:.2f} s")
    print(
        f"14 idle wallets {idle_cost:.2f} -> {deferred_cost:.2f} s "
        f"({100 * (1 - deferred_cost / idle_cost):.2f}% less)"
    )
    print(
        f"All wallets {eager_total:.2f} -> {mixed:.2f} s "
        f"({100 * (1 - mixed / eager_total):.2f}% less), 32 -> 4 checkpoints"
    )
    return accounts


def receipt(row, reference, success, size=10788):
    check(
        numbers(row, "reference accepted head")
        == (reference, int(success), reference + int(success)),
        "receipt height",
    )
    check(
        int(row["gas"]) > 0
        and numbers(row, "proof_bytes call_bytes") == (size - 484, size),
        "receipt size",
    )


def returning(folder, accounts):
    rows = load(folder, "return.csv", 9)
    modes = list(accounts)
    for j, row in enumerate(rows):
        t, k = divmod(j, 3)
        index = (k + t) % 3
        check(row["mode"] == modes[index], "unbalanced timing order")
        saved, offset = [(16, 8), (12, 4), (0, 0)][index]
        check(
            numbers(row, "trial position saved offset replayed blocks")
            == (t + 1, k, saved, offset, 16 - saved, index),
            "proving window",
        )
        check(int(row["cache_bytes"]) > 0, "encrypted state")
        check(timing(row, "ready_ms") > timing(row, "catch_ms", index > 0), "issuance")
        receipt(row, 16, True)
    print("Mode / maintenance s / median replay s / median ready s / combined s")
    for mode, prior in accounts.items():
        sample = [r for r in rows if r["mode"] == mode]
        catch, ready = [
            median(float(r[key]) / 1000 for r in sample)
            for key in ("catch_ms", "ready_ms")
        ]
        print(f"{mode} {prior:.2f} {catch:.2f} {ready:.2f} {prior + ready:.2f}")
    events = load(folder, "forward.csv", 4)
    for j, row in enumerate(events):
        check(row["case"] == ["pay", "same-version", "retry", "forward"][j], "case")
        ok = j in (0, 3)
        if ok:
            receipt(row, 16 + int(j == 3), True)
        else:
            check(
                numbers(row, "reference accepted head proof_bytes call_bytes")
                == (16, 0, 17, 10304, 10788)
                and int(row["gas"]) > 0,
                "competing receipt",
            )
        timing(row, "ready_ms", j == 3)
    print(
        f"Forwarded 45 after receiving 40, ready in {timing(events[-1], 'ready_ms'):.2f} s"
    )


def scale(folder):
    (row,) = load(folder, "long.csv", 1)
    check(
        numbers(row, "accounts stride history payer blocks offset")
        == (1024, 48, 1024, 1023, 20, 960),
        "long history",
    )
    receipt(row, 1024, True, 11172)
    view, catch, ready = [
        timing(row, k) for k in ("observe_ms", "catch_ms", "ready_ms")
    ]
    check(
        timing(row, "prove_ms") + timing(row, "witness_ms") <= catch < ready,
        "long timers",
    )
    print(
        f"1,024 events, view {view:.2f} s, replay {catch:.2f} s, "
        f"remaining {ready - catch:.2f} s, ready {ready:.2f} s"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, nargs="?", default=ROOT / "deferred")
    folder = parser.parse_args().folder
    returning(folder, cohort(folder))
    scale(folder)


if __name__ == "__main__":
    main()
