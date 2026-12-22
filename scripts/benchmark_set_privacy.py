#!/usr/bin/env python3
"""Evaluate public-set disclosure on synthetic transfers and exact wallet models."""

import argparse
from collections import Counter
from fractions import Fraction
from itertools import combinations
from math import comb
from pathlib import Path
import tempfile

from benchmark_inbox import ADAPTER, write_csv
from benchmark_overlap import (
    CONTRACT,
    SETTLE,
    array,
    encode,
    frontier,
    install,
    numbers,
    read,
    reject,
    send,
    sig,
    tree,
)
from benchmark_private_transfer import local_node
from benchmark_zether import setup_noir, timed_raw_proof
from overlap_fixtures import ZERO, SIZES, apply, folder, genesis, keys, sample, subset, word
from private_wallet import ListChange, Outbox, decode
from test_private_transfer import CHAIN, FORGE, POOL, ROOT, run

# Equal balances remove affordability as a distinguishing input in this experiment.
M, N, A, C = 4, 8, 1, 3
ORIGINAL = (1, 2, 3, 4)


def distribution(n, m, fixed):
    """Independent draws of m-fixed covers around fixed shared members."""
    if not 1 <= fixed <= m <= n:
        raise ValueError("Invalid set dimensions")
    return {
        k: Fraction(comb(m - fixed, k - fixed) * comb(n - m, m - k), comb(n - fixed, m - fixed))
        for k in range(max(fixed, 2 * m - n), m + 1)
    }


def evaluate(dist):
    if sum(dist.values()) != 1:
        raise ValueError("Invalid distribution")
    return dict(
        mean=sum(k * p for k, p in dist.items()),
        singleton=dist.get(1, 0),
        pair_only=dist.get(2, 0),
        reciprocal=sum(p / k for k, p in dist.items()),
    )


def skewed_single(n, m):
    """A known quarter of accounts issue three quarters of payments.

    For each possible list, weight the largest individual prior in the
    list by the common probability of drawing the remaining members.
    """
    active = n // 4
    high, low = Fraction(3, 4 * active), Fraction(1, 4 * (n - active))
    quiet = comb(n - active, m)
    return ((comb(n, m) - quiet) * high + quiet * low) / comb(n - 1, m - 1)


def report_models():
    # Payer is uniform. A fresh recipient is drawn independently and uniformly
    # in each list, or remains the same by policy. The observer knows the policy.
    for n in (8, 16, 32, 64, 128, 256):
        for m in SIZES:
            if m > n:
                continue
            for policy in ("single", "repeat", "redraw", "replace"):
                if policy in ("single", "repeat"):
                    dist = {m: Fraction(1)}
                else:
                    dist = distribution(n, m, 2 if policy == "redraw" else 1)
                stats = evaluate(dist)
                # In the independent-recipient policy only the payer must recur.
                # A recipient outside the intersection has probability 1/(m-1).
                # For identical sets the recipient marginal remains uniform.
                receiver = stats["reciprocal"]
                if policy == "replace":
                    receiver = sum(p / (m if k == m else m - 1) for k, p in dist.items())
                yield dict(
                    registry=n,
                    width=m,
                    policy=policy,
                    mean_common=float(stats["mean"]),
                    singleton=float(stats["singleton"]),
                    two_common=float(stats["pair_only"]),
                    payer_guess=float(stats["reciprocal"]),
                    recipient_guess=float(receiver),
                    skewed_payer_guess=float(skewed_single(n, m)) if policy in ("single", "repeat") else "",
                )


def pinned_model():
    """Uniform target independent of the first payment. The original payee is allowed."""
    for n in (8, 16, 32, 64, 128, 256):
        for m in SIZES:
            if m <= n:
                yield dict(
                    registry=n,
                    width=m,
                    payer_guess=1 / m,
                    eligible_targets=m - 1,
                    target_fraction=(m - 1) / (n - 1),
                    other_target_fraction=(m - 2) / (n - 2),
                    wait_fraction=(n - m) / (n - 1),
                )


def inputs():
    start = genesis(N)
    start[0][:] = [100] * N
    jobs = {}

    def add(name, state, ids, payee):
        first = 1000 + len(jobs) * 100
        coins = [[first + 2 * i, first + 2 * i + 1] for i in range(M)]
        jobs[name] = (subset(state, ids), ids.index(A), ids.index(payee), 1, coins, keys(ids))
        return apply(state, (None, ids, A, payee, 1, coins))

    post = add("original", start, ORIGINAL, C)
    final = add("next", post, (0, 1, 5, 6), 0)
    variants = {}
    for rest in combinations([i for i in range(N) if i != A], M - 1):
        ids = tuple(sorted((A, *rest)))
        for payee in rest:
            name = f"case{len(variants)}"
            variants[name] = (ids, payee)
            add(name, start, ids, payee)
    return jobs, variants, (start, post, final)


def build_call(project, name, ids, rows, anchor=ZERO):
    proof, words, _, _ = timed_raw_proof(project, name)
    path = frontier(tree(rows), ids)
    return encode(SETTLE, anchor, numbers(ids), array(path), (proof, len(proof)), array(words))


def disclosed(node, relay, data, ok):
    """Read the public index array and equality label back from the mined call."""
    if not ok:
        reject(node, data, "TagUsed")
    receipt = send(node, data, relay, success=ok)
    tx = node.call("eth_getTransactionByHash", receipt["transactionHash"])
    raw = tx["input"]
    if raw != data or not raw.startswith(sig(SETTLE)):
        raise ValueError("Transaction input mismatch")
    body = bytes.fromhex(raw[10:])

    def dynamic(slot):
        start = int.from_bytes(body[slot * 32 : (slot + 1) * 32], "big")
        count = int.from_bytes(body[start : start + 32], "big")
        return [body[start + 32 * i : start + 32 * (i + 1)] for i in range(1, count + 1)]

    ids = tuple(int.from_bytes(x, "big") for x in dynamic(1))
    words = dynamic(4)
    if len(ids) != M or len(words) != 3 + 18 * M:
        raise ValueError("Statement length mismatch")
    return ids, words[2 + 10 * M]


def experiment(node, project, variants, states):
    initial, post, final = [
        b"".join(sample(project, s, range(M)) + sample(project, s, range(M, N))) for s in states
    ]
    install(node, [M], initial, True)
    relay = node.call("eth_accounts")[1]
    original = build_call(project, "original", ORIGINAL, initial)
    packets = {}
    for name, (ids, _) in variants.items():
        data = build_call(project, name, ids, initial)
        check = node.call("eth_call", {"from": relay, "to": ADAPTER, "data": data}, "latest")
        if int(check, 16) != 1:
            raise ValueError(f"Invalid alternative {name} in isolation")
        packets[name] = data
    # Screen each locally prepared alternative before disclosing any of them.
    # The unfiltered control below submits every variant independently.
    tag0 = decode(original)[2]
    wallet = Outbox(project / "screen.sqlite", CHAIN, POOL, A, lambda _: tag0)
    wallet.create(0)
    wallet.release(0, original)
    screened = {}
    for name, data in packets.items():
        try:
            wallet.release(0, data, compete=True)
            screened[name] = 1
        except ListChange:
            screened[name] = 0
    base, tag = disclosed(node, relay, original, True)
    if base != ORIGINAL or read(node, "tree(uint256)", word(1)) != tree(post)[1]:
        raise ValueError("Unexpected initial payment")
    rows = []
    for name, data in [("repeat", original), *packets.items()]:
        with node.checkpoint():
            ids, other = disclosed(node, relay, data, False)
            expected, payee = variants.get(name, (ORIGINAL, C))
            if ids != expected or tag != other or read(node, "tree(uint256)", word(1)) != tree(post)[1]:
                raise ValueError("Unexpected replacement result")
            rows.append(
                dict(
                    packet=name,
                    ids=" ".join(map(str, ids)),
                    recipient=payee,
                    same_recipient=int(payee == C),
                    same_tag=1,
                    settled=0,
                    common=len(set(ids) & set(base)),
                    eligible=screened.get(name, 1),
                )
            )
    ids = (0, 1, 5, 6)
    nxt = build_call(project, "next", ids, post, tag)
    observed, new_tag = disclosed(node, relay, nxt, True)
    if observed != ids or new_tag == tag or read(node, "tree(uint256)", word(1)) != tree(final)[1]:
        raise ValueError("Next-version control failed")
    rows.append(
        dict(
            packet="next",
            ids=" ".join(map(str, ids)),
            recipient=0,
            same_recipient=0,
            same_tag=0,
            settled=1,
            common=len(set(ids) & set(base)),
        )
    )
    return rows


def verify(rows):
    # The transaction and next-version controls are not draws in either histogram.
    base = [r for r in rows if r["packet"].startswith("case")]
    allowed = [r for r in base if r["eligible"]]
    if (
        len(allowed) != 3
        or any(r["common"] != M for r in allowed)
        or {r["recipient"] for r in allowed} != set(ORIGINAL) - {A}
    ):
        raise ValueError("Wallet did not restrict alternatives to the original list")
    print(f"Pinned list admitted {len(allowed)}/{len(base)} alternatives")
    for fixed in (1, 2):
        sample_rows = [r for r in base if fixed == 1 or r["same_recipient"]]
        count = Counter(r["common"] for r in sample_rows)
        expected = distribution(N, M, fixed)
        if (
            len(sample_rows) != (105 if fixed == 1 else 15)
            or {k: Fraction(c, len(sample_rows)) for k, c in count.items()} != expected
        ):
            raise ValueError(f"Histogram mismatch for {fixed} shared endpoints")
        print("fixed members", fixed, "observed", sorted(count.items()), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--model-only", action="store_true")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    write_csv(args.out / "policies.csv", list(report_models()))
    write_csv(args.out / "pinned.csv", list(pinned_model()))
    if args.model_only:
        return
    if not (folder(M) / "verifier.bin").exists():
        parser.error("Generate width-4 fixtures using scripts/benchmark_overlap.py first")
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    jobs, variants, states = inputs()
    with tempfile.TemporaryDirectory(prefix="perc20-sets-") as tmp:
        project = setup_noir(Path(tmp), M, jobs)
        with local_node() as node:
            rows = experiment(node, project, variants, states)
        verify(rows)
        write_csv(args.out / "packets.csv", rows)


if __name__ == "__main__":
    main()
