#!/usr/bin/env python3
"""Measure matched, partially overlapping payments. Local Cancun gas study only."""

import argparse
import csv
import json
from pathlib import Path
from statistics import median
import subprocess
import tempfile

from benchmark_inbox import write_csv
from benchmark_overlap import CONTRACT, SETTLE, encode, install, packet, read, send, tree
from benchmark_private_transfer import local_node
from benchmark_zether import exchange, setup_js, setup_noir, timed_raw_proof
from overlap_fixtures import SIZES, apply, cases, folder, genesis, keys, sample, subset, word
from test_private_transfer import FORGE, ROOT, run

NAMES = ("first", "pending")
LIMIT = 119_000_000  # Measure gas beyond the normal transaction budget on both implementations.


def workload(m):
    start = genesis(2 * m)
    inputs, transfers = {}, []
    for name in NAMES:
        anchor, ids, payer, payee, amount, coins = cases(m)[name]
        if anchor is not None:
            raise ValueError("Both packets must use the initial reference")
        transfers.append(dict(ids=ids, payer=payer, payee=payee, amount=amount))
        inputs[name] = (subset(start, ids), ids.index(payer), ids.index(payee), amount, coins, keys(ids))
    if set(transfers[0]["ids"]) & set(transfers[1]["ids"]) != {2, 3}:
        raise ValueError("Expected shared members B and C")
    return inputs, dict(funds=start[0], transfers=transfers)


def expected(project, m):
    state = genesis(2 * m)
    roots = []
    for name in NAMES:
        state = apply(state, cases(m)[name])
        rows = sample(project, state, range(m)) + sample(project, state, range(m, 2 * m))
        roots.append(tree(b"".join(rows))[1])
    return roots


def prepare(project, m, start):
    calls, timings = [], {}
    for name in NAMES:
        args, tag, _ = packet(m, name, start)
        proof, words, pre, prove = timed_raw_proof(project, name)
        if words != args[4][0]:
            raise RuntimeError(f"Unexpected public inputs for {name}")
        calls.append((encode(SETTLE, *args[:3], (proof, len(proof)), args[4]), tag, len(proof)))
        if name == "first":
            timings.update(prepare_ms=pre, prove_ms=prove)
    return calls, timings


def settle(node, calls, roots):
    result = {}
    relay = node.call("eth_accounts")[1]
    with node.checkpoint():
        for stage, (data, tag, size), root in zip(("first", "second"), calls, roots):
            tx = send(node, data, relay, limit=LIMIT)
            if read(node, "checkpoint(bytes32)", tag) != root or read(node, "tree(uint256)", word(1)) != root:
                raise RuntimeError(f"Post-state mismatch at {stage}")
            result[stage] = dict(
                gas=int(tx["gasUsed"], 16), proof_bytes=size, calldata_bytes=(len(data) - 2) // 2
            )
    return result


def record(m, trial, protocol, cost, result):
    a, b = result["first"], result["second"]
    timing = {}
    if "prepare_ms" in result:
        timing = dict(
            prepare_ms=round(result["prepare_ms"], 3),
            prove_ms=round(result["prove_ms"], 3),
            total_ms=round(result["prepare_ms"] + result["prove_ms"], 3),
        )
    return dict(
        width=m,
        registry=2 * m,
        shared=2,
        trial=trial,
        protocol=protocol,
        setup_gas=cost,
        first_gas=a["gas"],
        second_gas=b["gas"],
        first_proof_bytes=a["proof_bytes"],
        second_proof_bytes=b["proof_bytes"],
        first_call_bytes=a["calldata_bytes"],
        second_call_bytes=b["calldata_bytes"],
        **timing,
    )


def compare(work, m, trials):
    inputs, scenario = workload(m)
    project = setup_noir(work, m, inputs)
    roots = expected(project, m)
    start = (folder(m) / "genesis.bin").read_bytes()
    saved = []
    with local_node(120_000_000) as node:
        with node.checkpoint():
            cost, _ = install(node, [m], start, True)
            with subprocess.Popen(
                ["node", "relay.cjs", node.url, str(m), json.dumps(scenario)],
                cwd=work,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                text=True,
            ) as worker:
                try:
                    init = exchange(worker)
                    if not init["ready"]:
                        raise RuntimeError("Missing AZ configuration")
                    for i in range(trials + 1):
                        for method in ("P", "AZ") if i % 2 else ("AZ", "P"):
                            if method == "P":
                                calls, result = prepare(project, m, start)
                                saved.append(calls)
                                result.update(settle(node, calls, roots))
                            else:
                                result = exchange(worker, "trial")
                            if i:
                                yield record(m, i, method, cost if method == "P" else init["initGas"], result)
                        print(f"width {m}, paired trial {i}/{trials}", flush=True)
                finally:
                    worker.stdin.close()
                    if worker.wait(timeout=15):
                        raise RuntimeError("AZ worker failed")
        # Replay the exact same proof bytes after changing only the counter representation.
        plain, _ = install(node, [m], start, False)
        for i, calls in enumerate(saved):
            gas = settle(node, calls, roots)
            if i:
                yield record(m, i, "plain", plain, gas)


def summarize(rows):
    for m in sorted({int(r["width"]) for r in rows}):
        group = [r for r in rows if int(r["width"]) == m]
        medians = {}
        for protocol in ["AZ", "P", "plain"]:
            data = [r for r in group if r["protocol"] == protocol]
            if not data or sorted(int(r["trial"]) for r in data) != list(range(1, len(data) + 1)):
                raise ValueError(f"Incomplete trial list for {protocol}")
            medians[protocol] = {
                k: median(float(r[k]) for r in data)
                for k in data[0]
                if k not in ["width", "registry", "shared", "trial", "protocol"] and data[0][k] != ""
            }
            print(m, protocol, len(data), medians[protocol], flush=True)
        if len({sum(r["protocol"] == p for r in group) for p in medians}) != 1:
            raise ValueError("Unpaired samples")
        for k in ["first_gas", "second_gas"]:
            print(m, k, "percent lower", round(100 * (1 - medians["P"][k] / medians["AZ"][k]), 2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--sizes", nargs="+", type=int, choices=SIZES, default=SIZES)
    parser.add_argument("--trials", type=int, default=5)
    parser.add_argument("--summary", action="store_true")
    args = parser.parse_args()
    if args.summary:
        with args.csv.open() as stream:
            summarize(list(csv.DictReader(stream)))
        return
    if args.trials < 1 or len(set(args.sizes)) != len(args.sizes):
        parser.error("Use a positive trial count and unique widths")
    if not all((folder(m) / "genesis.bin").is_file() for m in args.sizes):
        parser.error("Generate overlap fixtures with scripts/benchmark_overlap.py first")
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    with tempfile.TemporaryDirectory(prefix="perc20-overlap-az-") as d:
        work = Path(d)
        setup_js(work)
        rows = []
        for m in args.sizes:
            current = list(compare(work, m, args.trials))
            summarize(current)
            rows.extend(current)
        args.csv.parent.mkdir(parents=True, exist_ok=True)
        write_csv(args.csv, rows)


if __name__ == "__main__":
    main()
