"""Real EVM proofs of account payments with no public account indices."""

import argparse
from dataclasses import dataclass
from itertools import permutations
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from time import perf_counter_ns

from benchmark_inbox import ADAPTER, DEPLOYER, cast, write_csv
from benchmark_overlap import array, encode, read, send, sig
from benchmark_private_transfer import local_node
from log_wallet import Curve, Directory, Record, SOURCE, Wallet, inputs, word
from test_private_transfer import (
    BB,
    CHAIN,
    FORGE,
    NARGO,
    POOL,
    ROOT,
    run,
    write_creation_code,
)

CONTRACT = "solidity/src/PERC20PrivateLog.sol"
BYTECODE = "target/perc20_private_log.json"
PROFILES = [(8, 4), (256, 4), (256, 8), (256, 16)]


def ms(start):
    return round((perf_counter_ns() - start) / 1e6, 3)


def compile_profile(path, n, cap):
    shutil.copytree(SOURCE / "src", path / "src")
    shutil.copy(SOURCE / "Nargo.toml", path)
    (path / "src/size.nr").write_text(
        f"pub(crate) global DEPTH: u32 = {n.bit_length() - 1};\npub(crate) global CAP: u32 = {cap};\n"
    )
    run(NARGO, "compile", cwd=path)
    args = ["-b", BYTECODE, "-t", "evm"]
    gates = run(BB, "gates", *args, cwd=path, stdout=subprocess.PIPE)
    size = json.loads(gates.stdout)["functions"][0]["circuit_size"]
    run(BB, "write_vk", *args, "-o", "target/evm", cwd=path)
    out = ROOT / f"solidity/out/log/n{n}h{cap}"
    out.mkdir(parents=True, exist_ok=True)
    source = out / f"LogN{n}H{cap}Verifier.sol"
    run(
        BB,
        "write_solidity_verifier",
        "-k",
        "target/evm/vk",
        "-t",
        "evm",
        "--optimized",
        "-o",
        source,
        cwd=path,
    )
    write_creation_code(source.relative_to(ROOT), out / "verifier.bin")
    return (out / "verifier.bin").read_bytes(), size


def install(node, code, directory, cap):
    tx = send(node, "0x" + code.hex(), DEPLOYER, deploy=True)
    contract = node.deploy(
        CONTRACT + ":PERC20PrivateLog",
        tx["contractAddress"],
        "0x" + word(directory.root).hex(),
        str(cap),
    )
    node.call("anvil_setCode", ADAPTER, node.call("eth_getCode", contract, "latest"))
    return node.call("eth_accounts")[1]


@dataclass(frozen=True)
class Packet:
    call: str
    record: Record
    height: int
    proof_size: int
    scan_ms: float
    witness_ms: float
    prove_ms: float


def expect_refusal(project, args, reason):
    inputs(project / "Prover.toml", args)
    try:
        run(
            NARGO,
            "execute",
            cwd=project,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
    except subprocess.CalledProcessError as e:
        if reason not in e.stderr + e.stdout:
            raise
        return
    raise RuntimeError("expected witness constraint " + reason)


class Trial:
    def __init__(self, node, project, curve, n, cap):
        self.node, self.project, self.curve, self.cap = node, project, curve, cap
        code, self.gates = compile_profile(project, n, cap)
        self.initial = [0 if i in (1, 4) else 100 for i in range(n)]
        self.wallets = [Wallet.create(i, b) for i, b in enumerate(self.initial)]
        self.directory = Directory([w.enroll(curve) for w in self.wallets], CHAIN, POOL)
        self.relay = install(node, code, self.directory, cap)
        self.topic = cast(
            "keccak",
            "Appended(uint256,bytes32,bytes32,uint64,bytes32,bytes32,uint64,bytes32)",
        )
        self.reset()

    def reset(self):
        self.records = []
        self.prefix = 0

    def issue(self, payer, receiver, amount, controls=False):
        start = perf_counter_ns()
        segments, expected_tag = self.wallets[payer].prepare(
            self.directory, self.records, self.curve, receiver, amount, self.cap
        )
        prepare = ms(start)
        p = self.project
        args = segments[-1]
        if controls:
            # The first credit is the only funding of the second wallet.
            expect_refusal(p, dict(args, amounts=[0] * self.cap), "insufficient funds")
            expect_refusal(p, dict(args, amount=31), "insufficient funds")
            expect_refusal(
                p, dict(args, amounts=[31] + args["amounts"][1:]), "credit opening"
            )
            expect_refusal(p, dict(args, prefix=0), "history mismatch")
            expect_refusal(
                p,
                dict(args, recipient_path=args["sender_path"]),
                "recipient enrollment",
            )
        if len(segments) == 2 and len(self.records) == 5:
            expect_refusal(
                p, dict(args, carried=args["carried"] + 1), "wrong continuation"
            )
        proofs, statements = bytearray(), bytearray()
        witness = proving = 0
        for part in segments:
            proof, data, w, elapsed = self.prove(part)
            witness += w
            proving += elapsed
            x = [
                int.from_bytes(data[i : i + 32], "big") for i in range(0, len(data), 32)
            ]
            fields = (
                "chain",
                "pool",
                "registry",
                "start",
                "height",
                "prior",
                "prefix",
                "before",
                "after",
            )
            if len(x) != 15 or x[:9] != [part[k] for k in fields]:
                raise RuntimeError("unexpected public statement")
            if part["after"] and any(x[9:]):
                raise RuntimeError("intermediate proof contains payment data")
            proofs.extend(proof)
            statements.extend(data)
        if x[9] != expected_tag or x[6] != self.prefix:
            raise RuntimeError("unexpected payment tag or reference")
        call = encode(
            "settle(bytes,bytes32[])",
            (bytes(proofs), len(proofs)),
            array(bytes(statements)),
        )
        return Packet(
            call,
            Record(*x[9:]),
            len(self.records),
            len(proofs),
            prepare,
            round(witness, 3),
            round(proving, 3),
        )

    def prove(self, args):
        p = self.project
        inputs(p / "Prover.toml", args)
        start = perf_counter_ns()
        run(NARGO, "execute", "call", cwd=p, stdout=subprocess.DEVNULL)
        witness = ms(start)
        start = perf_counter_ns()
        run(
            BB,
            "prove",
            "-b",
            BYTECODE,
            "-w",
            "target/call.gz",
            "-k",
            "target/evm/vk",
            "-o",
            "target/bench",
            "-t",
            "evm",
            cwd=p,
        )
        proving = ms(start)
        proof = (p / "target/bench/proof").read_bytes()
        data = (p / "target/bench/public_inputs").read_bytes()
        return proof, data, witness, proving

    def deliver(self, packet, success=True):
        node = self.node
        receipt = send(node, packet.call, self.relay, success=success)
        tx = node.call("eth_getTransactionByHash", receipt["transactionHash"])
        if tx["input"] != packet.call:
            raise RuntimeError("call changed")
        if success:
            (event,) = receipt["logs"]
            if event["address"].lower() != ADAPTER or event["topics"] != [
                self.topic,
                "0x" + word(len(self.records) + 1).hex(),
            ]:
                raise RuntimeError("unexpected event")
            log = bytes.fromhex(event["data"][2:])
            words = [
                int.from_bytes(log[i : i + 32], "big") for i in range(0, len(log), 32)
            ]
            # Only authenticated on-chain event contents enter the next wallet.
            row = Record(*words[:-1])
            self.prefix = row.extend(self.prefix)
            if row != packet.record or self.prefix != words[-1]:
                raise RuntimeError("receipt mismatch")
            self.records.append(row)
        elif receipt["logs"]:
            raise RuntimeError("unexpected log after refusal")
        head = node.call("eth_call", {"to": ADAPTER, "data": sig("height()")}, "latest")
        if int(head, 16) != len(self.records) or read(
            node, "prefix(uint256)", word(len(self.records))
        ) != word(self.prefix):
            raise RuntimeError("head mismatch")
        return dict(
            reference=packet.height,
            accepted=int(success),
            head=len(self.records),
            proof_bytes=packet.proof_size,
            call_bytes=(len(packet.call) - 2) // 2,
            gas=int(receipt["gasUsed"], 16),
        )

    def check_wallets(self, states):
        for i, (funds, version) in enumerate(states):
            local = self.wallets[i].scan(self.directory, self.records, self.curve)
            if local[:3] != (funds, version, self.prefix):
                raise RuntimeError("wallet disagrees with ideal ledger")


def schedules(t):
    # Anvil rollback does not clear the local event cursor from a prior scenario.
    t.reset()
    # Three mutually exclusive payments and an independent incoming credit.
    specs = {
        "pay": (0, 1, 30),
        "change": (0, 3, 100),
        "cancel": (0, 4, 0),
        "credit": (2, 0, 10),
    }
    drafts = {key: t.issue(*p) for key, p in specs.items()}
    if any(p.height for p in drafts.values()):
        raise RuntimeError("all permutation drafts must reference genesis")
    if len({p.record.tag for p in drafts.values()}) != 2:
        raise RuntimeError("label pattern")
    rows = []

    def apply(name, packet, ok):
        detail = t.deliver(packet, ok)
        detail.update(
            scan_ms=packet.scan_ms,
            witness_ms=packet.witness_ms,
            prove_ms=packet.prove_ms,
        )
        rows.append(dict(schedule=label, packet=name, **detail))

    checked = set()
    for order in permutations(drafts):
        with t.node.checkpoint():
            label = " ".join(order)
            t.reset()
            used = set()
            states = [[v, 0] for v in t.initial]
            for key in (*order, order[0]):
                s, r, value = specs[key]
                apply(key, drafts[key], s not in used)
                if s not in used:
                    used.add(s)
                    states[s][0] -= value
                    states[s][1] += 1
                    states[r][0] += value
            # Recheck each of the six distinct ordered ledgers once.
            actual = tuple(t.records)
            if actual not in checked:
                t.check_wallets(states)
                checked.add(actual)
    if len(checked) != 6:
        raise RuntimeError("missing winning pair")
    with t.node.checkpoint():
        t.reset()
        label = "full"
        apply("pay", drafts["pay"], True)
        later = t.issue(1, 3, 20, controls=True)
        apply("credit", drafts["credit"], True)
        apply("forward", later, True)
        apply("conflict", drafts["change"], False)
        for i, (a, b, x) in enumerate(
            [(0, 2, 80), (1, 4, 10), (4, 3, 3), (3, 1, 5), (1, 0, 5)]
        ):
            apply("next" + str(i), t.issue(a, b, x), True)
        apply("boundary", t.issue(0, 7, 5), True)
        apply("third", t.issue(7, 4, 105), True)
        apply("replay", drafts["pay"], False)
        t.check_wallets(
            [(0, 3), (0, 3), (170, 1), (118, 1), (112, 1), (100, 0), (100, 0), (0, 1)]
        )
    return rows


def paired(t):
    """Compare the explicitly allowed disclosure, never the randomized bytes."""
    rows = []
    views = []
    for world, (a, b, c, d) in enumerate([(0, 1, 2, 3), (2, 4, 3, 7)]):
        with t.node.checkpoint():
            t.reset()
            labels, view = {}, []
            states = [[v, 0] for v in t.initial]
            # Synthetic descriptions stay in the harness, outside the public view.
            specs = [
                (a, b, 30 + 20 * world),
                (a, d, 25 + 20 * world),
                (c, a, 10),
                (b, d, 20),
                (a, 5, 2),
            ]
            drafts = [t.issue(*s) for s in specs[:3]]
            for j, (i, ok) in enumerate(
                [(0, True), (2, True), (1, False), (0, False), (3, True), (4, True)]
            ):
                s, r, value = specs[i]
                if i >= len(drafts):
                    drafts.append(t.issue(s, r, value))
                p = drafts[i]
                detail = t.deliver(p, ok)
                if ok:
                    states[s][0] -= value
                    states[s][1] += 1
                    states[r][0] += value
                # The passive accounts can examine a notice before acceptance.
                disclosed = []
                for k in (5, 6):
                    _, _, _, amounts, salts, _ = t.wallets[k].scan(
                        t.directory, [p.record], t.curve
                    )
                    if salts[0]:
                        disclosed.append((k, amounts[0]))
                if disclosed != ([(r, value)] if r in (5, 6) else []):
                    raise RuntimeError("unexpected passive disclosure")
                label = labels.setdefault(p.record.tag, len(labels))
                projection = dict(
                    step=j,
                    handle=i,
                    label=label,
                    exposed=repr(disclosed),
                    **{k: v for k, v in detail.items() if k != "gas"},
                )
                view.append(projection)
                rows.append(dict(world=world, **projection, gas=detail["gas"]))
            t.check_wallets(states)
            views.append(view)
    if views[0] != views[1]:
        raise RuntimeError("different structural leakage")
    return rows


def measurements(t, repetitions):
    rows = []
    for trial in range(1, repetitions + 1):
        with t.node.checkpoint():
            t.reset()
            for i, args in enumerate([(0, 1, 30), (1, 2, 20), (2, 0, 110)]):
                p = t.issue(*args)
                receipt = t.deliver(p)
                rows.append(
                    dict(
                        registry=t.directory.n,
                        stride=t.cap,
                        gates=t.gates,
                        trial=trial,
                        step=i,
                        **receipt,
                        scan_ms=p.scan_ms,
                        witness_ms=p.witness_ms,
                        prove_ms=p.prove_ms,
                    )
                )
            t.check_wallets([(180, 1), (10, 1), (10, 1)])
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument(
        "--quick", action="store_true", help="eight accounts at stride four only"
    )
    parser.add_argument("--trials", type=int, default=3)
    opts = parser.parse_args()
    if opts.trials < 1:
        parser.error("at least one measured trial")
    opts.out.mkdir(exist_ok=True, parents=True)
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    rows = []
    with tempfile.TemporaryDirectory(prefix="perc20-log-") as tmp:
        path = Path(tmp)
        curve = Curve(path / "curve")
        for n, cap in PROFILES[:1] if opts.quick else PROFILES:
            with local_node() as node:
                t = Trial(node, path / f"{n}-{cap}", curve, n, cap)
                if (n, cap) == (8, 4):
                    write_csv(opts.out / "paired.csv", paired(t))
                    records = schedules(t)
                    write_csv(opts.out / "schedules.csv", records)
                    print(len(records), "schedule decisions", flush=True)
                rows.extend(measurements(t, opts.trials))
                write_csv(opts.out / "profiles.csv", rows)
                print(
                    n,
                    cap,
                    t.gates,
                    "gates",
                    len(rows),
                    "measurements to date",
                    flush=True,
                )


if __name__ == "__main__":
    main()
