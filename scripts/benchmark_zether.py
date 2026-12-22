#!/usr/bin/env python3
"""Compare two complete transfer implementations with matched local workloads."""

import argparse
import csv
import json
from pathlib import Path
import shutil
from statistics import median
import subprocess
import tempfile
import time

from benchmark_private_transfer import ZERO, SIZES, cast, folder, install, local_node
from test_private_transfer import BB, FORGE, NARGO, PROJECT, ROOT, run, trace, witness

UPSTREAM = "https://github.com/Consensys-inc-archive/anonymous-zether.git"
REV = "be12ba6336607b26f235730a0c792a00d79625b5"
PACKAGE = ROOT / "scripts/zether"
QUIET = dict(stdout=subprocess.DEVNULL)


def setup_js(work):
    for name in ["package.json", "package-lock.json", "relay.cjs"]:
        shutil.copy(PACKAGE / name, work)
    run("git", "init", "-q", "az", cwd=work)
    run("git", "fetch", "--depth=1", UPSTREAM, REV, cwd=work / "az")
    run("git", "checkout", "-q", "--detach", REV, cwd=work / "az")
    run("npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund", cwd=work)


def setup_noir(work, n, inputs=None, *, cancellation=False):
    project = work / f"pool{n}"
    project.mkdir()
    shutil.copy(PROJECT / "Nargo.toml", project)
    shutil.copytree(PROJECT / "src", project / "src")
    (project / "src/size.nr").write_text(f"pub(crate) global N: u32 = {n};\n")
    if cancellation:
        shutil.copy(PROJECT / "cancellation.nr", project / "src/mode.nr")
    if inputs is None:
        inputs = {name: trace(n)[name] for name in ["first", "other_payer"]}
    for name, args in inputs.items():
        witness(project, *args)
        (project / "Prover.toml").rename(project / f"{name}.toml")
    run(NARGO, "compile", cwd=project)
    run(
        BB,
        "write_vk",
        "-b",
        "target/perc20_private_transfer.json",
        "-o",
        "target/evm",
        "-t",
        "evm",
        cwd=project,
    )
    return project


def timed_raw_proof(project, name):
    # Both intervals include process startup and file I/O. Verification is
    # performed by the deployed verifier after the timer has stopped.
    start = time.perf_counter_ns()
    run(NARGO, "execute", name, "-p", name, cwd=project, **QUIET)
    mid = time.perf_counter_ns()
    run(
        BB,
        "prove",
        "-b",
        "target/perc20_private_transfer.json",
        "-w",
        f"target/{name}.gz",
        "-k",
        "target/evm/vk",
        "-o",
        "target/bench",
        "-t",
        "evm",
        cwd=project,
        **QUIET,
    )
    end = time.perf_counter_ns()
    output = project / "target/bench"
    proof = (output / "proof").read_bytes()
    words = (output / "public_inputs").read_bytes()
    return proof, words, (mid - start) / 1e6, (end - mid) / 1e6


def timed_proof(project, n, name):
    proof, words, prepare, prove = timed_raw_proof(project, name)
    if words != (folder(n) / name / "public_inputs").read_bytes():
        raise RuntimeError("Public inputs disagree with the verifier fixtures")
    inputs = ",".join("0x" + words[i : i + 32].hex() for i in range(0, len(words), 32))
    data = cast(
        "calldata", "settle(bytes32,bytes,bytes32[])", ZERO, "0x" + proof.hex(), "[" + inputs + "]"
    )
    return data, len(proof), prepare, prove


def perc_trial(node, project, n):
    result = {}
    relay = node.call("eth_accounts")[1]
    with node.checkpoint():
        for stage, name in [("first", "first"), ("second", "other_payer")]:
            data, size, prepare, prove = timed_proof(project, n, name)
            if stage == "first":
                result.update(prepare_ms=prepare, prove_ms=prove)
            result[stage] = dict(
                gas=node.transact(relay, data), proof_bytes=size, calldata_bytes=(len(data) - 2) // 2
            )
    return result


def exchange(proc, cmd=None):
    if cmd:
        print(cmd, file=proc.stdin, flush=True)
    response = proc.stdout.readline()
    if not response:
        raise RuntimeError("Zether worker stopped unexpectedly")
    return json.loads(response)


def compare(work, n, trials):
    project = setup_noir(work, n)
    with local_node() as node:
        install(node, n)
        with subprocess.Popen(
            ["node", "relay.cjs", node.url, str(n)],
            cwd=work,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        ) as worker:
            try:
                if not exchange(worker).get("ready"):
                    raise RuntimeError("Missing baseline configuration")
                policy = exchange(worker, "policy")
                print(n, policy, flush=True)
                methods = [
                    ("PERC-20", lambda: perc_trial(node, project, n)),
                    ("AZ", lambda: exchange(worker, "trial")),
                ]
                for i in range(trials + 1):
                    for protocol, call in methods if i % 2 else methods[::-1]:
                        r = call()
                        if i == 0:
                            continue  # warm-up
                        first, second = r["first"], r["second"]
                        if any(first[k] != second[k] for k in ["proof_bytes", "calldata_bytes"]):
                            raise RuntimeError("Unexpected statement size variation")
                        yield dict(
                            members=n,
                            trial=i,
                            protocol=protocol,
                            first_gas=first["gas"],
                            second_gas=second["gas"],
                            proof_bytes=first["proof_bytes"],
                            calldata_bytes=first["calldata_bytes"],
                            prepare_ms=round(r["prepare_ms"], 3),
                            prove_ms=round(r["prove_ms"], 3),
                            total_ms=round(r["prepare_ms"] + r["prove_ms"], 3),
                        )
            finally:
                worker.stdin.close()
                if worker.wait(timeout=15):
                    raise RuntimeError("Zether worker failed")


def summary(rows):
    for n in SIZES:
        for p in ["AZ", "PERC-20"]:
            sample = [r for r in rows if int(r["members"]) == n and r["protocol"] == p]
            if not sample:
                continue
            print(
                n,
                p,
                len(sample),
                {
                    k: median(float(r[k]) for r in sample)
                    for k in sample[0]
                    if k not in ["members", "trial", "protocol"]
                },
                flush=True,
            )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--trials", type=int, default=11)
    parser.add_argument("--summary", action="store_true")
    args = parser.parse_args()
    if args.summary:
        with args.csv.open() as f:
            summary(list(csv.DictReader(f)))
        return
    if args.trials < 1:
        parser.error("positive trial count required")
    if any(not (folder(n) / "verifier.bin").is_file() for n in SIZES):
        parser.error("run python3 scripts/test_private_transfer.py --all first")
    run(FORGE, "build", "solidity/src/PERC20PrivateTransfer.sol", "--skip", "test", "--quiet", cwd=ROOT)
    with tempfile.TemporaryDirectory(prefix="perc20-az-") as directory:
        work = Path(directory)
        setup_js(work)
        rows = []
        for n in SIZES:
            current = list(compare(work, n, args.trials))
            summary(current)
            rows.extend(current)
        args.csv.parent.mkdir(parents=True, exist_ok=True)
        with args.csv.open("w", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=rows[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)


if __name__ == "__main__":
    main()
