#!/usr/bin/env python3
"""Run overlapping-set proofs in a fresh local Cancun registry for each width."""

import argparse
from functools import lru_cache
from hashlib import sha256
from pathlib import Path
import shutil
import tempfile
import time

from benchmark_inbox import ADAPTER, DEPLOYER, RpcError, cast, write_csv
from benchmark_private_transfer import local_node
from overlap_fixtures import PROJECT, SIZES, ZERO, apply, cases, folder, generate, genesis, sample, word
from test_private_transfer import FORGE, ROOT, run

SETTLE = "settle(bytes32,uint256[],bytes32[],bytes,bytes32[])"
INIT = "start(uint256,uint256[],address[])"
CAP = 2**24
CONTRACT = "solidity/src/PERC20Overlap.sol"
# Each successful case is applied to the live model, independent of its reference.
TRACES = {
    "interleaved": ("first", "pending", "again", "forward", "!conflict", "!first"),
    "reversed": ("pending", "first", "!conflict"),
    "alternative": ("conflict", "!first"),
}


@lru_cache(None)
def sig(name):
    return cast("sig", name)


def encode(signature, *args):
    """ABI for bytes32 and dynamic arrays of words or raw bytes (no CLI size limit)."""
    head, tail = b"", b""
    for arg in args:
        if isinstance(arg, bytes):
            if len(arg) != 32:
                raise ValueError("static word expected")
            head += arg
        else:
            value, count = arg
            head += word(32 * len(args) + len(tail))
            tail += word(count) + value + bytes(-len(value) % 32)
    return sig(signature) + (head + tail).hex()


def array(value):
    if len(value) % 32:
        raise ValueError("unaligned array")
    return value, len(value) // 32


def numbers(xs):
    return array(b"".join(map(word, xs)))


def tree(rows):
    n = len(rows) // 320
    nodes = [ZERO] * n + [sha256(rows[i : i + 320]).digest() for i in range(0, len(rows), 320)]
    for i in reversed(range(1, n)):
        nodes[i] = sha256(nodes[2 * i] + nodes[2 * i + 1]).digest()
    return nodes


def frontier(nodes, ids):
    pos = {len(nodes) // 2 + i for i in ids}
    result = []
    while pos != {1}:
        result.extend(nodes[i ^ 1] for i in sorted(pos) if i ^ 1 not in pos)
        pos = {i // 2 for i in pos}
    return b"".join(result)


def packet(m, name, rows, anchor=ZERO):
    path = folder(m) / name
    ids = cases(m)[name][1]
    proof = (path / "proof").read_bytes()
    inputs = (path / "public_inputs").read_bytes()
    tag = inputs[32 * (2 + 10 * m) : 32 * (3 + 10 * m)]
    siblings = frontier(tree(rows), ids)
    args = (anchor, numbers(ids), array(siblings), (proof, len(proof)), array(inputs))
    return args, tag, (path / "seconds").read_text()


def send(node, data, sender, deploy=False, success=True, limit=CAP):
    tx = {"from": sender, "data": data, "gas": hex(limit)}
    if not deploy:
        tx["to"] = ADAPTER
    h = node.call("eth_sendTransaction", tx)
    for _ in range(100):
        receipt = node.call("eth_getTransactionReceipt", h)
        if receipt is not None:
            if bool(int(receipt["status"], 16)) != success:
                raise RuntimeError(f"Unexpected receipt {receipt}")
            return receipt
        time.sleep(0.03)
    raise RuntimeError("receipt timeout")


def read(node, name, index):
    data = sig(name) + index.hex()
    return bytes.fromhex(node.call("eth_call", {"to": ADAPTER, "data": data}, "latest")[2:])


def reject(node, data, error):
    if node.accepts(data, sig(error + "()")):
        raise RuntimeError(f"Expected {error}")


def bad_genesis(node, data):
    try:
        node.call("eth_call", {"from": DEPLOYER, "to": ADAPTER, "data": data}, "latest")
    except RpcError as exc:
        if exc.data == sig("BadGenesis()"):
            return
        raise
    raise RuntimeError("Invalid genesis was accepted")


def install(node, widths, rows, preallocate, *, verifier_dir=folder):
    verifiers = []
    for width in widths:
        data = "0x" + (verifier_dir(width) / "verifier.bin").read_bytes().hex()
        receipt = send(node, data, DEPLOYER, deploy=True)
        verifiers.append(int(receipt["contractAddress"], 16))
    pool = node.deploy(CONTRACT + ":PERC20Overlap", str(preallocate).lower())
    node.call("anvil_setCode", ADAPTER, node.call("eth_getCode", pool, "latest"))
    data = encode(INIT, word(len(rows) // 320), numbers(widths), numbers(verifiers))
    costs = [int(send(node, data, DEPLOYER)["gasUsed"], 16)]
    bad_genesis(node, data)
    bad_genesis(node, sig("seal()"))
    bad_genesis(node, encode("append(bytes32[])", array(rows[:320] * 2)))
    for i in range(0, len(rows), 320 * 32):
        data = encode("append(bytes32[])", array(rows[i : i + 320 * 32]))
        costs.append(int(send(node, data, DEPLOYER)["gasUsed"], 16))
    costs.append(int(send(node, sig("seal()"), DEPLOYER)["gasUsed"], 16))
    bad_genesis(node, sig("seal()"))
    bad_genesis(node, encode("append(bytes32[])", array(rows[:320])))
    if read(node, "checkpoint(bytes32)", ZERO) != tree(rows)[1]:
        raise RuntimeError("Genesis mismatch")
    if max(costs) > CAP:
        raise RuntimeError("Initialization exceeded transaction budget")
    return sum(costs), max(costs)


def controls(node, args):
    anchor, selection, path, proof, inputs = args
    ids, length = selection
    siblings = path[0]
    for changed in [ids[:32] + ids[:32] + ids[64:], ids[32:64] + ids[:32] + ids[64:]]:
        reject(node, encode(SETTLE, anchor, array(changed), path, proof, inputs), "BadSelection")
    for changed in [siblings[32:], siblings + ZERO, ZERO + siblings[32:]]:
        reject(node, encode(SETTLE, anchor, selection, array(changed), proof, inputs), "UnknownSnapshot")
    reject(node, encode(SETTLE, word(1), selection, path, proof, inputs), "UnknownSnapshot")
    reject(node, encode(SETTLE, anchor, numbers(range(length)), path, proof, inputs), "UnknownSnapshot")


def replay(node, m, project, mixed=False, preallocate=True):
    start = (folder(m) / "genesis.bin").read_bytes()
    first = (folder(m) / "first.bin").read_bytes()
    widths = [m, 4] if mixed else [m]
    init_gas, max_init = install(node, widths, start, preallocate)
    relay = node.call("eth_accounts")[1]
    packets, payments = {}, {}
    for name, payment in cases(m).items():
        width = 4 if mixed and name in ("pending", "conflict") else m
        payments[name] = cases(width)[name]
        ref = payment[0]
        packets[name] = packet(width, name, first if ref else start, packets[ref][1] if ref else ZERO)
    if packets["first"][1] != packets["conflict"][1] or packets["first"][1] == packets["again"][1]:
        raise RuntimeError("wrong tag equality across sets")
    controls(node, packets["first"][0])
    rows, roots = [], {(): tree(start)[1], ("first",): tree(first)[1]}
    for scenario, order in TRACES.items():
        with node.checkpoint():
            state, accepted = genesis(2 * m), ()
            for i, label in enumerate(order):
                name = label.lstrip("!")
                args, tag, seconds = packets[name]
                data = encode(SETTLE, *args)
                ok = label == name
                if not ok:
                    reject(node, data, "TagUsed")
                receipt = send(node, data, relay, success=ok, limit=CAP if preallocate else 59_000_000)
                if ok:
                    state = apply(state, payments[name])
                    accepted = tuple(sorted((*accepted, name)))
                    if accepted not in roots:
                        # Re-encrypt the entire registry from plaintext and aggregated
                        # coins in Noir. Compare even the unselected rows via the root.
                        records = sample(project, state, range(m)) + sample(project, state, range(m, 2 * m))
                        roots[accepted] = tree(b"".join(records))[1]
                    if read(node, "checkpoint(bytes32)", tag) != roots[accepted]:
                        raise RuntimeError(f"Wrong checkpoint at {label}")
                if read(node, "tree(uint256)", word(1)) != roots[accepted]:
                    raise RuntimeError(f"Wrong live state at {label}")
                rows.append(
                    dict(
                        registry=2 * m,
                        width=args[1][1],
                        mixed=int(mixed),
                        scenario=scenario,
                        index=i,
                        payment=name,
                        success=int(ok),
                        gas=int(receipt["gasUsed"], 16),
                        calldata_bytes=(len(data) - 2) // 2,
                        proof_bytes=args[3][1],
                        siblings=args[2][1],
                        prove_verify_s=seconds,
                        init_gas=init_gas,
                        max_init=max_init,
                        preallocate=int(preallocate),
                        root=roots[accepted].hex(),
                    )
                )
    print(
        f"m={m} mixed={mixed} mask={preallocate} first gas={rows[0]['gas']} bytes={rows[0]['calldata_bytes']}",
        flush=True,
    )
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--reuse", action="store_true")
    parser.add_argument("--sizes", nargs="+", type=int, choices=SIZES, default=SIZES)
    args = parser.parse_args()
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    rows = []
    for m in args.sizes:
        if not args.reuse:
            generate(m)
        with tempfile.TemporaryDirectory(prefix="perc20-expected-") as directory:
            project = Path(directory)
            shutil.copy(PROJECT / "Nargo.toml", project)
            shutil.copytree(PROJECT / "src", project / "src")
            (project / "src/size.nr").write_text(f"pub(crate) global N: u32 = {m};\n")
            with local_node() as node:
                rows.extend(replay(node, m, project))
            if m == 128:
                with local_node() as node:
                    control = replay(node, m, project, preallocate=False)
                    if [r["root"] for r in rows[-len(control) :]] != [r["root"] for r in control]:
                        raise RuntimeError("Storage encoding changed the state")
                    rows.extend(control)
            if m == 8 and 4 in args.sizes:
                with local_node() as node:
                    rows.extend(replay(node, m, project, mixed=True))
    args.csv.parent.mkdir(parents=True, exist_ok=True)
    write_csv(args.csv, rows)


if __name__ == "__main__":
    main()
