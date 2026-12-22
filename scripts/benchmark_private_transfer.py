#!/usr/bin/env python3
"""Replay actual independent transactions in explicitly mined local Cancun blocks."""

import argparse
from contextlib import contextmanager
from pathlib import Path
import socket
import subprocess
import time
from urllib.error import URLError

from benchmark_inbox import ADAPTER, ANVIL, Anvil, DEPLOYER, cast, write_csv
from test_private_transfer import folder, SIZES, FORGE, ROOT, generate, run

ZERO = "0x" + "00" * 32
CASES = {
    "payer": ["other_payer"],
    "payee": ["other_payee"],
    "forward": ["first", "forward"],
    "repeat": ["first", "again"],
    "tail": ["tail", "back"],
    "shared": ["first", "other_payer"],
    "credit": ["credit", "first", "all_funds"],
    "delayed": [f"cover{i}" for i in range(1, 9)] + ["first", "later_conflict"],
}


def inputs(name, n):
    data = (folder(n) / name / "public_inputs").read_bytes()
    if len(data) != (3 + 18 * n) * 32:
        raise RuntimeError(f"Unexpected statement length: {name}, n={n}")
    return ["0x" + data[i:i+32].hex() for i in range(0, len(data), 32)]


def encode(name, n):
    parent = {"back": "tail", "again": "first", "forward": "first", "all_funds": "credit", "later_conflict": "cover8"}
    if name.startswith("cover") and name != "cover1":
        parent[name] = f"cover{int(name[-1])-1}"
    anchor = inputs(parent[name], n)[2 + 10*n] if name in parent else ZERO
    proof = (folder(n) / name / "proof").read_bytes()
    calldata = cast("calldata", "settle(bytes32,bytes,bytes32[])", anchor, "0x" + proof.hex(),
                    "[" + ",".join(inputs(name, n)) + "]")
    return calldata, len(proof)


def install(node, n):
    verifier = "0x" + (folder(n) / "verifier.bin").read_bytes().hex()
    tx = node.call("eth_sendTransaction", {"from": DEPLOYER, "data": verifier, "gas": hex(6000000)})
    for _ in range(100):
        receipt = node.call("eth_getTransactionReceipt", tx)
        if receipt:
            deployed = receipt["contractAddress"]
            break
        time.sleep(0.03)
    else:
        raise RuntimeError("Verifier deployment timed out")
    pool = node.deploy("solidity/src/PERC20PrivateTransfer.sol:PERC20PrivatePool", deployed, str(n))
    node.call("anvil_setCode", ADAPTER, node.call("eth_getCode", pool, "latest"))
    genesis = "[" + ",".join(inputs("first", n)[2:2 + 10*n]) + "]"
    node.transact(DEPLOYER, cast("calldata", "initialize(bytes32[])", genesis))


def replay(node, n):
    install(node, n)
    relay = node.call("eth_accounts")[1]
    encoded = {name: encode(name, n) for name in sorted({c for names in CASES.values() for c in names})}
    rows = []
    node.call("evm_setAutomine", False)
    for scenario, names in CASES.items():
        with node.checkpoint():
            nonce = int(node.call("eth_getTransactionCount", relay, "latest"), 16)
            hashes = []
            for index, name in enumerate(names):
                data, _ = encoded[name]
                hashes.append(node.call("eth_sendTransaction", {
                    "from": relay, "to": ADAPTER, "gas": hex(4800000), "nonce": hex(nonce+index), "data": data,
                }))
            node.call("evm_mine")
            receipts = [node.call("eth_getTransactionReceipt", h) for h in hashes]
            if not all(receipts) or len({r["blockHash"] for r in receipts}) != 1:
                raise RuntimeError("Transactions split across blocks")
            for index, (name, receipt) in enumerate(zip(names, receipts)):
                success = int(receipt["status"], 16)
                if success != int(name not in ("later_conflict", "all_funds")) or int(receipt["transactionIndex"], 16) != index:
                    raise RuntimeError(f"Unexpected receipt for {scenario} {name}: {receipt}")
                if int(receipt["gasUsed"], 16) > 4800000:
                    raise RuntimeError("Expected gasUsed for one transaction")
                data, size = encoded[name]
                rows.append(dict(members=n, scenario=scenario, tx_index=index, fixture=name, success=success,
                                 gas=int(receipt["gasUsed"], 16), proof_bytes=size,
                                 calldata_bytes=(len(data)-2)//2, block_hash=receipt["blockHash"]))
    return rows


@contextmanager
def local_node(gas_limit=60_000_000):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    with subprocess.Popen([ANVIL, "--host", "127.0.0.1", "--port", str(port), "--chain-id", "31337",
                           "--hardfork", "cancun", "--gas-limit", str(gas_limit), "--silent"], cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as proc:
        try:
            node = Anvil(port)
            for _ in range(60):
                if proc.poll() is not None:
                    raise RuntimeError("Anvil exited")
                try:
                    if int(node.call("eth_chainId"), 16) == 31337:
                        break
                except URLError:
                    time.sleep(0.1)
            else:
                raise RuntimeError("No local Anvil chain")
            yield node
        finally:
            proc.terminate()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--reuse", action="store_true", help="use already generated pool fixtures")
    parser.add_argument("--all", action="store_true", help="measure every supported group size")
    args = parser.parse_args()
    run(FORGE, "build", "solidity/src/PERC20PrivateTransfer.sol", "--skip", "test", "--quiet", cwd=ROOT)
    rows = []
    for n in SIZES if args.all else (4,):
        if not args.reuse:
            generate(n)
        with local_node() as node:
            rows.extend(replay(node, n))
    args.csv.parent.mkdir(parents=True, exist_ok=True)
    write_csv(args.csv, rows)


if __name__ == "__main__":
    main()
