#!/usr/bin/env python3
"""Check a durable outbox on synthetic proof-backed calls, including a cancellation race."""

import argparse
from hashlib import blake2s
from itertools import permutations
from pathlib import Path
import tempfile

from benchmark_inbox import ADAPTER, write_csv
from benchmark_overlap import CONTRACT, install, read, reject, send, tree
from benchmark_private_transfer import local_node
from benchmark_set_privacy import A, M, N, ORIGINAL, build_call
from benchmark_zether import setup_noir
from overlap_fixtures import OUT, apply, genesis, keys, sample, subset, word
from private_wallet import Outbox, Refused, decode
from test_private_transfer import BB, CHAIN, FORGE, NARGO, POOL, ROOT, run, write_creation_code

RACE = ("pay", "change", "cancel")
NEXT = (0, 1, 5, 6)


def expected_tag(version):
    # Public synthetic test material, independently recompute the expected wallet tag.
    msg = (
        b"PERC20-SPEND-v01"
        + CHAIN.to_bytes(8, "big")
        + POOL.to_bytes(20, "big")
        + word(keys([A])[0])
        + version.to_bytes(8, "big")
    )
    return b"\0" + blake2s(msg).digest()[:31]


def prepare(work):
    start = genesis(N)
    jobs, cases = {}, {}

    def add(name, state, ids, payer, payee, value):
        base = 9000 + 100 * len(jobs)
        coins = [[base + 2 * i, base + 2 * i + 1] for i in range(M)]
        jobs[name] = (subset(state, ids), ids.index(payer), ids.index(payee), value, coins, keys(ids))
        cases[name] = (None, ids, payer, payee, value, coins)
        return apply(state, cases[name])

    add("pay", start, ORIGINAL, A, 3, 40)
    add("change", start, ORIGINAL, A, 4, 15)
    add("cancel", start, ORIGINAL, A, 3, 0)
    add("outside", start, NEXT, A, 0, 20)
    credit = add("credit", start, (1, 2, 5, 7), 2, A, 10)
    states = {"genesis": start, "credit": credit}
    for winner in RACE:
        state = apply(credit, cases[winner])
        states[winner] = state
        states["after_" + winner] = add("after_" + winner, state, NEXT, A, 0, 20)

    project = setup_noir(work, M, jobs, cancellation=True)
    run(NARGO, "test", cwd=project)
    # Separate build and verifier. Do not replace the payment-only fixtures.
    out = OUT / "wallet"
    out.mkdir(parents=True, exist_ok=True)
    contract = out / "WalletHonkVerifier.sol"
    run(
        BB,
        "write_solidity_verifier",
        "-k",
        "target/evm/vk",
        "-o",
        contract,
        "-t",
        "evm",
        "--optimized",
        cwd=project,
    )
    write_creation_code(contract.relative_to(ROOT), out / "verifier.bin")
    rows = {
        k: b"".join(sample(project, s, range(M)) + sample(project, s, range(M, N))) for k, s in states.items()
    }
    calls = {}
    for name, (_, ids, *_) in cases.items():
        if name.startswith("after_"):
            calls[name] = build_call(project, name, ids, rows[name[6:]], expected_tag(0))
        else:
            calls[name] = build_call(project, name, ids, rows["genesis"])
    return out, calls, rows, states


def expect_refusal(fn, *args, **kwargs):
    try:
        fn(*args, **kwargs)
    except Refused:
        return
    raise RuntimeError("unexpected wallet release or rotation")


def exercise(node, work, calls, rows, states, order):
    db = work / ("-".join(order) + ".sqlite")

    def reopen():
        return Outbox(db, CHAIN, POOL, A, expected_tag)

    # In this isolated test we designate when the node snapshot becomes final.
    def checkpoint(tag):
        return read(node, "checkpoint(bytes32)", tag)

    mined = {}

    def confirmed(tag):
        return (checkpoint(tag), mined[tag]) if tag in mined else None

    relay = node.call("eth_accounts")[1]
    result = []
    live = "genesis"

    def deliver(name, data, ok):
        nonlocal live
        domain, ids, tag = decode(data)
        if not ok:
            reject(node, data, "TagUsed")
        receipt = send(node, data, relay, success=ok)
        tx = node.call("eth_getTransactionByHash", receipt["transactionHash"])
        if tx["input"] != data or domain != word(CHAIN) + word(POOL):
            raise RuntimeError("mined calldata mismatch")
        if ok:
            mined[tag] = tx["input"]
            live = name
        expected = tree(rows[live])[1]
        if read(node, "tree(uint256)", word(1)) != expected or checkpoint(tag) != expected:
            raise RuntimeError(f"encrypted registry mismatch for {order}, {name}")
        funds, counters, _ = states[live]
        result.append(
            dict(
                order=" ".join(order),
                packet=name,
                ids=" ".join(map(str, ids)),
                same_tag=int(tag == expected_tag(0)),
                success=int(ok),
                balance=funds[A],
                version=counters[A],
                gas=int(receipt["gasUsed"], 16),
                calldata_bytes=(len(data) - 2) // 2,
                root=expected.hex(),
            )
        )

    wallet = reopen()
    wallet.create(0)
    released = {"pay": wallet.release(0, calls["pay"], handle="pay")}
    wallet.pause(0)
    before = int(node.call("eth_getBlockByNumber", "latest", False)["timestamp"], 16)
    node.call("evm_increaseTime", 30 * 86400)
    node.call("evm_mine")
    after = int(node.call("eth_getBlockByNumber", "latest", False)["timestamp"], 16)
    if after - before < 30 * 86400:
        raise RuntimeError("insufficient simulated delay")
    wallet = reopen()
    expect_refusal(wallet.retry, 0)
    wallet.pause(0, False)
    if wallet.retry(0) != released["pay"]:
        raise RuntimeError("restart changed packet")
    deliver("credit", calls["credit"], True)
    expect_refusal(wallet.advance, 0, confirmed)
    expect_refusal(wallet.release, 0, calls["outside"], compete=True)
    for name in RACE[1:]:
        released[name] = wallet.release(0, calls[name], handle=name, compete=True)
    if reopen().retry(0) != released["cancel"]:
        raise RuntimeError("restart lost cancellation")
    for i, name in enumerate(order):
        deliver(name, released[name], i == 0)
    expect_refusal(wallet.advance, 0, lambda _: None)
    expect_refusal(wallet.release, 0, calls["outside"], compete=True)
    version = reopen().advance(0, confirmed)
    if reopen().last_result() != (0, order[0]):
        raise RuntimeError("recovered the wrong winning authorization")
    expect_refusal(wallet.retry, 0)
    nxt = "after_" + order[0]
    data = reopen().release(version, calls[nxt], handle=nxt)
    if decode(data)[2] == expected_tag(0):
        raise RuntimeError("unchanged tag")
    deliver(nxt, data, True)
    if wallet.advance(version, confirmed) != 2 or reopen().last_result() != (1, nxt):
        raise RuntimeError("wrong version")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    with tempfile.TemporaryDirectory(prefix="perc20-wallet-") as directory:
        work = Path(directory)
        out, calls, rows, states = prepare(work)
        with local_node() as node:
            install(node, [M], rows["genesis"], True, verifier_dir=lambda _: out)
            check = node.call(
                "eth_call",
                {"from": node.call("eth_accounts")[1], "to": ADAPTER, "data": calls["outside"]},
                "latest",
            )
            if int(check, 16) != 1:
                raise RuntimeError("out-of-list control must be valid in isolation")
            results = []
            for order in permutations(RACE):
                with node.checkpoint():
                    results.extend(exercise(node, work, calls, rows, states, order))
    args.out.parent.mkdir(parents=True, exist_ok=True)
    write_csv(args.out, results)
    print("Verified 6 orderings, 30 receipts and encrypted roots")


if __name__ == "__main__":
    main()
