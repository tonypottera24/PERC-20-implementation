"""Compare two live ledgers after the same history and check recursive wallet disclosures."""

import argparse
from pathlib import Path
import subprocess
import tempfile

from benchmark_inbox import write_csv
from benchmark_private_transfer import local_node
from benchmark_recursive_log import restore_after_probe
from benchmark_zether import exchange, setup_js
from incremental_log import Head
from online_trace import FUNDS, H, N, W, Trace, require

TRIALS = 5
# Each branch starts with four hidden parties. Keys 14 and 15 only receive.
WORLDS = ((0, 2, 1, 5), (1, 6, 0, 7))
PASSIVE = (14, 15)


def counts():
    versions = [0] * N
    versions[3] = versions[4] = H // 2
    return versions


def log_pair(trace):
    with restore_after_probe(trace.probe):
        payments = [trace.draft(i, 2, 40) for i in (0, 1)]
        results = []
        for req, ready in payments:
            info = trace.probe.deliver(req)
            require(info["reference"] == H, "mismatched reference")
            results.append(
                dict(
                    gas=info["gas"],
                    proof_bytes=info["proof_bytes"],
                    calldata_bytes=info["call_bytes"],
                    ready_ms=ready,
                )
            )
        trace.check([60, 60, 85, *FUNDS[3:]], [1, 1, *counts()[2:]])
        return results


def compare(trace, out, js):
    rows = []
    with (
        local_node() as az,
        subprocess.Popen(
            ["node", "relay.cjs", az.url, str(N)],
            cwd=js,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        ) as worker,
    ):
        try:
            require(exchange(worker)["ready"], "AZ startup")
            history = exchange(worker, "history")["receipts"]
            require(len(history) == H, "AZ history length")
            write_csv(out / "az-history.csv", history)
            for trial in range(TRIALS + 1):
                for position, system in enumerate(
                    ("AZ", "Log") if trial % 2 else ("Log", "AZ")
                ):
                    if system == "AZ":
                        result = exchange(worker, "trial")
                        pair = [result["first"], result["second"]]
                    else:
                        pair = log_pair(trace)
                    print("pair", trial, system, pair, flush=True)
                    if trial == 0:
                        continue
                    for i, info in enumerate(pair):
                        rows.append(
                            dict(
                                trial=trial,
                                position=position,
                                system=system,
                                accounts=N,
                                history=H,
                                payer=i,
                                recipient=2,
                                amount=40,
                                gas=info["gas"],
                                proof_bytes=info["proof_bytes"],
                                calldata_bytes=info["calldata_bytes"],
                                ready_ms=round(info["ready_ms"], 3),
                            )
                        )
                if trial:
                    write_csv(out / "az-log.csv", rows)
        finally:
            worker.stdin.close()
            require(worker.wait(timeout=30) == 0, "AZ worker failed")


def paired(trace, out):
    """Two histories diverge above one real checkpoint. Compare only declared metadata."""
    probe = trace.probe
    original = [w.state for w in trace.clients]
    rows = []
    for world, (a, b, c, d) in enumerate(WORLDS):
        with restore_after_probe(probe):
            balances, versions = FUNDS.copy(), counts()
            labels, drafts = {}, {}
            specs = [
                (a, b, 30 + 20 * world),
                (a, 14, 0),
                (c, a, 10),
                (b, d, 20),
                (a, 15, 2),
            ]

            def issue(j):
                s, r, value = specs[j]
                client = trace.clients[s]
                start = client.state.head
                client.sync(
                    start,
                    probe.records[start.height :],
                    Head(len(probe.records), probe.prefix),
                )
                checkpoint = client.state.checkpoint
                require(checkpoint is not None, "expected a saved proof")
                if j == 1:
                    require(
                        checkpoint is drafts[0][1],
                        "competitors must reuse the same checkpoint",
                    )
                req, _ = trace.draft(s, r, value)
                require(req.height > W, "expected recursive route")
                drafts[j] = req, checkpoint
                labels.setdefault(req.record.tag, len(labels))

            for j in range(3):
                issue(j)
            for step, j in enumerate((2, 0, 1, 0, 3, 4)):
                if j not in drafts:
                    issue(j)
                req, checkpoint = drafts[j]
                s, r, value = specs[j]
                visible = []
                for i in PASSIVE:
                    scan = trace.actors[i].scan(
                        trace.directory, [req.record], trace.curve
                    )
                    if scan[4][0]:
                        visible.append((i, scan[3][0]))
                require(
                    visible == ([(r, value)] if r in PASSIVE else []), "passive notice"
                )
                ok = step not in (2, 3)
                info = probe.deliver(req, ok)
                if ok:
                    balances[s] -= value
                    balances[r] += value
                    versions[s] += 1
                rows.append(
                    dict(
                        world=world,
                        step=step,
                        handle=j,
                        label=labels[req.record.tag],
                        exposed=repr(visible),
                        saved=checkpoint.height,
                        **info,
                    )
                )
                print("paired", rows[-1], flush=True)
            trace.check(balances, versions)
            for client, state in zip(trace.clients, original, strict=True):
                client.state = state

    def projected(row):
        return {k: v for k, v in row.items() if k not in ("world", "gas", "saved")}

    require(
        list(map(projected, rows[:6])) == list(map(projected, rows[6:])),
        "different projections",
    )
    write_csv(out / "paired-recursive.csv", rows)


def experiments(trace, out, js):
    require(
        all(w.state.offset == 8 and w.state.head.height == H for w in trace.clients),
        "saved height",
    )
    paired(trace, out)
    compare(trace, out, js)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    args.out.mkdir(exist_ok=True, parents=True)
    with (
        tempfile.TemporaryDirectory(prefix="perc20-online-") as tmp,
        local_node() as node,
    ):
        path = Path(tmp)
        js = path / "js"
        js.mkdir()
        setup_js(js)
        trace = Trace(node, path)
        trace.history(args.out)
        experiments(trace, args.out, js)


if __name__ == "__main__":
    main()
