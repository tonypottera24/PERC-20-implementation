"""Compare two independent local EVMs using identical payments and log references."""

import argparse
from contextlib import contextmanager
from copy import copy
from pathlib import Path
import tempfile
from time import perf_counter_ns

from benchmark_inbox import ADAPTER, DEPLOYER, write_csv
from benchmark_overlap import array, encode, send
from benchmark_private_log import CONTRACT, FORGE, ROOT, Packet, Trial, ms, run
from benchmark_private_transfer import local_node
from log_wallet import Curve, Record, word
from recursive_log import ANCHOR, Prover, compile_family, verifier, words

COMPACT = "solidity/src/PERC20RecursiveLog.sol"


def install(other, old, code):
    # Deploy the exact same short verifier creation code on both chains.
    profile = f"n{old.directory.n}h{old.cap}"
    short = (ROOT / "solidity/out/log" / profile / "verifier.bin").read_bytes()
    addr = send(other, "0x" + short.hex(), DEPLOYER, deploy=True)["contractAddress"]
    long = send(other, "0x" + code.hex(), DEPLOYER, deploy=True)["contractAddress"]
    adapter = other.deploy(
        COMPACT + ":PERC20RecursiveLog",
        addr,
        long,
        "0x" + word(old.directory.root).hex(),
        str(old.cap),
    )
    other.call("anvil_setCode", ADAPTER, other.call("eth_getCode", adapter, "latest"))
    new = copy(old)
    new.node = other
    new.reset()
    return new


def packet(proof, data, h, scan, witness, proving):
    call = encode("settle(bytes,bytes32[])", (proof, len(proof)), array(data))
    return Packet(
        call,
        Record(*words(data[-192:], 6)),
        h,
        len(proof),
        scan,
        round(witness, 3),
        round(proving, 3),
    )


def draft(t, prover, payment, cold=False):
    payer, recipient, value = payment
    start = perf_counter_ns()
    parts, tag = t.wallets[payer].prepare(
        t.directory, t.records, t.curve, recipient, value, t.cap
    )
    scan = ms(start)
    h = len(t.records)
    old = [t.prove(part) for part in parts]
    a = packet(
        b"".join(p[0] for p in old),
        b"".join(p[1] for p in old),
        h,
        scan,
        sum(p[2] for p in old),
        sum(p[3] for p in old),
    )
    if len(parts) == 1:
        proof, data, w, elapsed = old[0]
        pi = words(data, 15)
        if [pi[i] for i in (3, 5, 7, 8)] != [0] * 4:
            raise RuntimeError("expected a complete direct statement")
        data = b"".join(word(x) for x in (pi[:3] + [pi[4], pi[6]] + pi[9:]))
        times = dict(
            reused=0,
            prefix_witness_ms=0,
            prefix_prove_ms=0,
            final_witness_ms=w,
            final_prove_ms=elapsed,
        )
    else:
        proof, data, times = prover.compress(parts, cold)
    b = packet(
        proof,
        data,
        h,
        scan,
        times["prefix_witness_ms"] + times["final_witness_ms"],
        times["prefix_prove_ms"] + times["final_prove_ms"],
    )
    if (
        a.record != b.record
        or b.record.tag != tag
        or parts[-1]["prefix"] != t.prefix
        or words(data, 11)[:5] != [parts[-1][k] for k in ANCHOR]
    ):
        raise RuntimeError("different public payment")
    return payment, a, b, times


@contextmanager
def restore_after_probe(trial):
    records, prefix = trial.records.copy(), trial.prefix
    with trial.node.checkpoint():
        try:
            yield
        finally:
            trial.records, trial.prefix = records, prefix


def schedule(t, r, prover, out, sizes):
    states = [[x, 0] for x in t.initial]
    rows = []

    def deliver(label, pair, accept=True, probe=False):
        (payer, payee, value), a, b, times = pair
        x, y = t.deliver(a, accept), r.deliver(b, accept)
        if t.prefix != r.prefix or t.records != r.records:
            raise RuntimeError("log divergence")
        if accept and not probe:
            states[payer][0] -= value
            states[payer][1] += 1
            states[payee][0] += value
        row = dict(
            case=label,
            reference=a.height,
            head=x["head"],
            accepted=int(accept),
            rolled_back=int(probe),
            segments=max(1, (a.height + t.cap - 1) // t.cap),
            scan_ms=a.scan_ms,
            **times,
        )
        for name, receipt, p in [("seg", x, a), ("single", y, b)]:
            for k in ("gas", "call_bytes", "proof_bytes"):
                row[name + "_" + k] = receipt[k]
            row[name + "_witness_ms"] = p.witness_ms
            row[name + "_prove_ms"] = p.prove_ms
        rows.append(row)
        print(label, a.height, x["gas"], y["gas"], times, flush=True)

    for j, spec in enumerate(
        [(0, 1, 30), (1, 2, 20), (2, 0, 10), (3, 0, 10), (0, 1, 1)]
    ):
        deliver("short" + str(j), draft(t, prover, spec))
    held = draft(t, prover, (0, 1, 1))
    replacement = draft(t, prover, (0, 4, 0))
    deliver("credit", draft(t, prover, (3, 0, 5)))
    deliver("delayed", held)
    deliver("conflict", replacement, False)
    deliver("retry", held, False)
    for h in range(7, 13):
        deliver("next" + str(h), draft(t, prover, (0, 1, 1), cold=h == 9))
    # Same reference, same payer and amount, independent randomness.
    # Roll back the cold trial on both chains, retaining the wallet cache.
    cold = draft(t, prover, (0, 1, 1), cold=True)
    with restore_after_probe(t), restore_after_probe(r):
        deliver("cold", cold, probe=True)
    deliver("warm", draft(t, prover, (0, 1, 1)))
    deliver("next14", draft(t, prover, (0, 1, 1)))
    deliver("forward", draft(t, prover, (1, 7, 20)))
    if states != [
        [85, 11],
        [0, 2],
        [110, 1],
        [85, 2],
        [0, 0],
        [100, 0],
        [100, 0],
        [120, 0],
    ]:
        raise RuntimeError("unexpected ideal ledger")
    t.check_wallets(states)
    r.check_wallets(states)
    write_csv(out / "recursive.csv", rows)
    write_csv(
        out / "recursive-circuits.csv",
        [dict(accounts=t.directory.n, stride=t.cap, direct=t.gates, **sizes)],
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    opts = parser.parse_args()
    opts.out.mkdir(parents=True, exist_ok=True)
    run(FORGE, "build", CONTRACT, COMPACT, "--skip", "test", "--quiet", cwd=ROOT)
    with (
        tempfile.TemporaryDirectory(prefix="perc20-rec-") as tmp,
        local_node() as first,
        local_node() as second,
    ):
        path = Path(tmp)
        t = Trial(first, path / "segment", Curve(path / "curve"), 8, 4)
        sizes = compile_family(path, t.project)
        r = install(second, t, verifier(path))
        schedule(t, r, Prover(path), opts.out, sizes)


if __name__ == "__main__":
    main()
