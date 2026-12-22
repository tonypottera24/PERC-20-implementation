#!/usr/bin/env python3
"""One local registry, six verifier widths and only previously issued, genuine proofs."""

import argparse
from itertools import product
from pathlib import Path
import re

from benchmark_inbox import ADAPTER, write_csv
from benchmark_overlap import CONTRACT, install, encode, packet, read, reject, send, tree, SETTLE
from benchmark_private_transfer import local_node
from overlap_fixtures import SIZES, ZERO, folder, generate, word
from private_wallet import decode
from test_private_transfer import FORGE, ROOT, run


class PublicQueue:
    """The only input to the decision rule is a handle and the label it received at issuance."""

    def __init__(self, labels):
        self.labels = labels.copy()
        self.seen = set()

    def deliver(self, handle):
        label = self.labels.get(handle)
        if label is None or label in self.seen:
            return False
        self.seen.add(label)
        return True


def issue(node, genesis, relay):
    # Each projection uses immutable rows. Extend its authentication path
    # to all 256 rows without changing the proof or its public inputs.
    packets, labels, table, keys, verifiers = {}, {}, {}, [], set()
    for width in SIZES:
        path = folder(width)
        source = (path / f"Overlap{width}HonkVerifier.sol").read_text()
        vk = re.search(r"constant VK_HASH = (0x[0-9a-fA-F]+);", source).group(1)
        words = int(re.search(r"constant REAL_NUMBER_PUBLIC_INPUTS = (\d+);", source).group(1))
        verifier = read(node, "verifier(uint256)", word(width))
        if verifier == ZERO or verifier in verifiers or words != 3 + 18 * width:
            raise RuntimeError("wrong verifier configuration")
        verifiers.add(verifier)
        if not genesis.startswith((path / "genesis.bin").read_bytes()):
            raise RuntimeError("local projection differs from the common genesis")
        keys.append(dict(width=width, public_words=words, vk_hash=vk))
        for role, name in enumerate(("first", "pending")):
            args, tag, _ = packet(width, name, genesis)
            call = encode(SETTLE, *args)
            _, ids, observed = decode(call)
            if tag == ZERO or observed != tag or len(ids) != width:
                raise RuntimeError("wrong statement")
            tx = {"from": relay, "to": ADAPTER, "data": call}
            if int(node.call("eth_call", tx, "latest"), 16) != 1:
                raise RuntimeError("fixture is not individually admissible")
            handle = f"{name}-{width}"
            packets[handle] = call
            labels[handle] = table.setdefault(tag, len(table))
            if labels[handle] != role:
                raise RuntimeError("unexpected equality pattern")
    if len({row["vk_hash"] for row in keys}) != len(SIZES):
        raise RuntimeError("expected different verification keys")
    return packets, labels, keys


def run_schedules(node, relay, packets, labels, genesis):
    records, final = [], {}
    for role, a, b in product(("first", "pending"), SIZES, SIZES):
        other = "pending" if role == "first" else "first"
        first = f"{role}-{a}"
        handles = (first, f"{role}-{b}", f"{other}-{b}", first)
        with node.checkpoint():
            model = PublicQueue(labels)
            prior = tree(genesis)[1]
            for index, handle in enumerate(handles):
                expected = model.deliver(handle)
                data = packets[handle]
                if not expected:
                    reject(node, data, "TagUsed")
                receipt = send(node, data, relay, success=expected)
                tx = node.call("eth_getTransactionByHash", receipt["transactionHash"])
                if tx["input"] != data:
                    raise RuntimeError("cached bytes changed")
                _, ids, tag = decode(data)
                root = read(node, "tree(uint256)", word(1))
                logs = receipt["logs"]
                if expected:
                    if len(logs) != 1 or bytes.fromhex(logs[0]["topics"][1][2:]) != tag:
                        raise RuntimeError("wrong settlement event")
                    if (
                        bytes.fromhex(logs[0]["data"][2:]) != root
                        or read(node, "checkpoint(bytes32)", tag) != root
                    ):
                        raise RuntimeError("checkpoint and event disagree")
                elif logs or root != prior:
                    raise RuntimeError("a rejected delivery changed the registry")
                prior = root
                records.append(
                    dict(
                        first=role,
                        a=a,
                        b=b,
                        index=index,
                        handle=handle,
                        width=len(ids),
                        label=labels[handle],
                        predicted=int(expected),
                        observed=int(receipt["status"], 16),
                        root=root.hex(),
                        gas=int(receipt["gasUsed"], 16),
                    )
                )
            final[role, a, b] = prior
    for a, b in product(SIZES, repeat=2):
        if final["first", a, b] != final["pending", b, a]:
            raise RuntimeError("different final roots in the two orders")
    return records


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--reuse", action="store_true", help="use all six benchmark_overlap fixtures")
    args = parser.parse_args()
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    if not args.reuse:
        for m in SIZES:
            generate(m)
    genesis = (folder(max(SIZES)) / "genesis.bin").read_bytes()
    with local_node() as node:
        install(node, SIZES, genesis, True)
        relay = node.call("eth_accounts")[1]
        packets, labels, keys = issue(node, genesis, relay)
        records = run_schedules(node, relay, packets, labels, genesis)
    args.out.mkdir(parents=True, exist_ok=True)
    write_csv(args.out / "family.csv", keys)
    write_csv(args.out / "deliveries.csv", records)
    print(
        len(keys),
        "keys,",
        len(packets),
        "issued packets,",
        len(records),
        "receipts,",
        sum(r["observed"] for r in records),
        "settled",
    )


if __name__ == "__main__":
    main()
