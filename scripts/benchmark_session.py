"""Compare private balances, public labels and EVM decisions with visible notice vectors."""

import argparse
from dataclasses import dataclass
from itertools import permutations
from pathlib import Path
import tempfile

from nacl.public import PrivateKey

from benchmark_inbox import ADAPTER, write_csv
from benchmark_overlap import CONTRACT, install, read, send, tree
from benchmark_private_transfer import local_node
from benchmark_receipt import enroll, verifier
from benchmark_relay import PublicQueue
from benchmark_zether import setup_noir
from private_receipt import BOX_BYTES, Opening, open_box
from private_wallet import ListChange, Outbox, ZERO, decode
from receipt_client import Checker, clean_prover, confirm, fresh, issue, word
from test_private_transfer import CHAIN, POOL, FORGE, ROOT, run

N = 16
SMALL = (1, 2, 3, 4)
WIDE = tuple(range(8))
PASSIVE = (3, 4, 6, 7)


@dataclass(frozen=True)
class Request:
    payer: int
    receiver: int
    amount: int
    ids: tuple


REQUESTS = {
    "pay": Request(1, 3, 30, SMALL),
    "change": Request(1, 2, 15, SMALL),
    "wide": Request(1, 5, 15, WIDE),
    "cancel": Request(1, 4, 0, SMALL),
    "other": Request(2, 6, 10, WIDE),
}


def prepare(base, node):
    secrets = [fresh() for _ in range(N)]
    view = [PrivateKey.generate() for _ in range(N)]
    directory = [bytes(k.public_key) for k in view]
    genesis = enroll(base / "enroll", secrets, [100] * N)
    keys = [genesis[320 * i : 320 * i + 64] for i in range(N)]
    projects = {m: setup_noir(base, m, {}, cancellation=True) for m in (4, 8)}
    locations = {m: verifier(p, m, cancellation=True) for m, p in projects.items()}
    install(node, [4, 8], genesis, True, verifier_dir=locations.__getitem__)
    initial = tree(genesis)[1]
    wallets = [Opening(CHAIN, POOL, i, 100, 0, initial) for i in range(N)]
    packets, labels, names = {}, {}, {}
    disclosures = []
    # Each draft is generated in isolation. Screen competing releases with
    # a common outbox below. The unrestricted arm bypasses that policy.
    for name, p in REQUESTS.items():
        m = len(p.ids)
        result = issue(
            clean_prover(projects[m], base / name),
            wallets[p.payer],
            secrets[p.payer],
            genesis,
            p.ids,
            p.receiver,
            p.amount,
            directory,
            cancel=p.amount == 0,
        )
        data = result["call"]
        vector = bytes.fromhex(result["notices"])
        _, ids, tag = decode(data)
        if (
            p.payer in PASSIVE
            or ids != p.ids
            or len(vector) != m * BOX_BYTES
            or read(node, "checkpoint(bytes32)", tag) != ZERO
        ):
            raise RuntimeError("unexpected issuer or packet")
        if (
            int(
                node.call(
                    "eth_call", {"from": node.call("eth_accounts")[1], "to": ADAPTER, "data": data}, "latest"
                ),
                16,
            )
            != 1
        ):
            raise RuntimeError("not individually admissible")
        labels[name] = names.setdefault(tag, len(names))
        if labels[name] != p.payer - 1:
            raise RuntimeError("unexpected cross-width label")
        for i in ids:
            if i not in PASSIVE:
                continue
            value = open_box(data, vector, i, bytes(view[i]))
            if value != (p.amount if i == p.receiver else 0):
                raise RuntimeError("passive notice disagrees with the ideal release")
            disclosures.append(dict(packet=name, width=m, label=labels[name], account=i, credit=value))
        packets[name] = (data, vector)
    pin = Outbox(base / "pin.sqlite", CHAIN, POOL, 1, lambda _: wallets[1].tag(secrets[1]))
    pin.create(0)
    for key in ("pay", "change", "cancel"):
        pin.release(0, packets[key][0], compete=key != "pay")
    try:
        pin.release(0, packets["wide"][0], compete=True)
    except ListChange:
        pass
    else:
        raise RuntimeError("expected a pinned wallet to refuse width change")
    return keys, wallets, secrets, list(map(bytes, view)), packets, labels, disclosures


def exercise(base, node, prepared):
    keys, wallets, secrets, views, packets, labels, _ = prepared
    relay = node.call("eth_accounts")[1]
    checker = Checker(base / "check")
    # Each distinct successful checkpoint is read at its own height. Reuse
    # the expensive row check only for exactly the same opening and root.
    checked = {}
    results = []
    for replacement in ("change", "wide"):
        offers = ("pay", replacement, "cancel", "other")
        for order in permutations(offers):
            with node.checkpoint():
                public = PublicQueue({h: labels[h] for h in offers})
                balances = [100] * N
                versions = [0] * N
                local = wallets.copy()
                root = local[0].root
                for index, name in enumerate(order + (order[0],)):
                    p = REQUESTS[name]
                    data, vector = packets[name]
                    # All five drafts were issued at version zero.
                    ideal = versions[p.payer] == 0 and balances[p.payer] >= p.amount
                    predicted = public.deliver(name)
                    if ideal != predicted:
                        raise RuntimeError("private guard differs from label replay")
                    receipt = send(node, data, relay, success=ideal)
                    observed = int(receipt["status"], 16)
                    tx = node.call("eth_getTransactionByHash", receipt["transactionHash"])
                    if tx["input"] != data or observed != ideal:
                        raise RuntimeError("unexpected settlement")
                    if observed:
                        event = confirm(node, receipt["transactionHash"], keys)
                        if event.previous != root:
                            raise RuntimeError("missed a checkpoint")
                        balances[p.payer] -= p.amount
                        balances[p.receiver] += p.amount
                        versions[p.payer] += 1
                        key = (name, root, event.root)
                        if key not in checked:
                            updated = []
                            for i, w in enumerate(local):
                                outgoing = (data, p.amount) if i == p.payer else None
                                updated.append(
                                    w.sync(event, vector, views[i], secrets[i], checker, outgoing=outgoing)
                                )
                            checked[key] = updated
                        local = checked[key]
                        root = event.root
                    elif receipt["logs"] or read(node, "tree(uint256)", word(1)) != root:
                        raise RuntimeError("a rejection changed the registry")
                    if any(
                        (w.balance, w.version, w.root) != (balances[i], versions[i], root)
                        for i, w in enumerate(local)
                    ):
                        raise RuntimeError("local opening and ideal ledger disagree")
                    results.append(
                        dict(
                            policy="pinned" if replacement == "change" else "unrestricted",
                            order=" ".join(order),
                            index=index,
                            packet=name,
                            label=labels[name],
                            ideal=int(ideal),
                            predicted=int(predicted),
                            observed=observed,
                            passive_balance=sum(balances[i] for i in PASSIVE),
                            root=root.hex(),
                        )
                    )
                if sum(versions) != 2 or sum(balances) != N * 100:
                    raise RuntimeError("unexpected version count or supply")
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    args = parser.parse_args()
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    with tempfile.TemporaryDirectory(prefix="perc20-session-") as tmp, local_node() as node:
        base = Path(tmp)
        prepared = prepare(base, node)
        results = exercise(base, node, prepared)
    args.out.mkdir(parents=True, exist_ok=True)
    write_csv(args.out / "disclosures.csv", prepared[-1])
    write_csv(args.out / "session.csv", results)
    print(
        len(prepared[-1]),
        "passive openings,",
        len(results),
        "decisions,",
        sum(r["observed"] for r in results),
        "successes",
    )


if __name__ == "__main__":
    main()
