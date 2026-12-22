"""Measure a genuinely post-settlement proof from an initially empty second wallet."""

import argparse
from dataclasses import replace
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from time import perf_counter_ns

from nacl.public import PrivateKey

from benchmark_inbox import write_csv
from benchmark_overlap import CONTRACT, install, send, tree
from benchmark_private_transfer import local_node
from benchmark_zether import setup_noir
from overlap_fixtures import OUT, SIZES
from private_receipt import Opening, BOX_BYTES, seal, word
from private_wallet import Refused, decode
from receipt_client import Checker, clean_prover, confirm, elapsed, fresh, inputs, issue, limbs, local_program
from test_private_transfer import CHAIN, POOL, BB, FORGE, NARGO, ROOT, run, write_creation_code

A, B, C = 1, 2, 3
# Only the initializer ever supplies initial encryption coins. It does
# not generate a post-payment state, plaintext or ciphertext.
ENROLL = """
fn main(secrets: [Key; N], funds: [u64; N], randomness: [Key; N]) {
    for i in 0..N {
        let pk = fixed_base_scalar_mul(valid_scalar(secrets[i]));
        let b = encrypt(fixed_base_scalar_mul(scalar_from_u64(funds[i])), valid_scalar(randomness[i]), pk);
        println(pk.x);
        println(pk.y);
        for j in 0..4 { println(b[j]); }
    }
}
"""


def enroll(path, secrets, funds):
    n = len(secrets)
    local_program(path, ENROLL, n)
    inputs(
        path / "Prover.toml",
        secrets=list(map(limbs, secrets)),
        funds=funds,
        randomness=[limbs(fresh()) for _ in range(n)],
    )
    log = run(NARGO, "execute", "--silence-warnings", cwd=path, stdout=subprocess.PIPE)
    values = [
        word(int(x, 0)) for x in log.stdout.splitlines() if re.fullmatch(r"0x[0-9a-fA-F]+|[0-9]+", x.strip())
    ]
    if len(values) != 6 * n:
        raise RuntimeError("incomplete public genesis")
    return b"".join(b"".join(values[i : i + 6]) + bytes(128) for i in range(0, len(values), 6))


def verifier(project, width, *, cancellation=False):
    kind = "Session" if cancellation else "Receipt"
    out = OUT / ("sessions" if cancellation else "receipts") / f"m{width}"
    out.mkdir(parents=True, exist_ok=True)
    contract = out / f"{kind}{width}HonkVerifier.sol"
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
    return out


def controls(before, event, packet, directory, view, secret, checker):
    """Refuse a missing, damaged or inconsistent opening, even in a valid new box."""
    notice = bytes.fromhex(packet["notices"])
    wrong = seal(event.call, directory, B, 29)
    damaged = bytearray(notice)
    damaged[decode(event.call)[1].index(B) * BOX_BYTES] ^= 1
    for row, item, cursor in [
        (event, b"", before),
        (event, bytes(damaged), before),
        (event, wrong, before),
        (event, notice, replace(before, balance=1)),
        (event, notice, replace(before, version=1)),
        (event, notice, replace(before, root=event.root, anchor=decode(event.call)[2])),
    ]:
        try:
            cursor.sync(row, item, view, secret, checker)
        except Refused:
            continue
        raise RuntimeError("invalid notification or cursor advanced")


def trial(node, project, path, genesis, funds, secrets, views, directory, check, trial_id):
    n = len(funds)
    m = n // 2
    ids = list(range(1, m + 1))
    # Same list for both payments. C is cover before receiving B's payment.
    keys = [genesis[320 * i : 320 * i + 64] for i in range(n)]
    root = tree(genesis)[1]
    wallets = [Opening(CHAIN, POOL, i, funds[i], 0, root) for i in range(n)]
    relay = node.call("eth_accounts")[1]
    client = path / "recipient"
    clean_prover(project, client / "prover")
    first = issue(
        clean_prover(project, path / "sender"), wallets[A], secrets[A], genesis, ids, B, 30, directory
    )
    start = perf_counter_ns()
    ra = send(node, first["call"], relay)
    first_ms = elapsed(start)
    # An exec boundary after the successful receipt. B reads all encrypted
    # successor rows directly from Anvil and never receives A's witness.
    start = perf_counter_ns()
    request = dict(
        port=int(node.url.rsplit(":", 1)[1]),
        txid=ra["transactionHash"],
        keys=[k.hex() for k in keys],
        directory=[k.hex() for k in directory],
        genesis_root=root.hex(),
        account=B,
        secret=secrets[B],
        viewing=views[B].hex(),
        notices=first["notices"],
        ids=ids,
        receiver=C,
        payment=20,
    )
    worker = Path(__file__).with_name("forward_receipt.py").resolve()
    output = subprocess.run(
        [sys.executable, worker],
        cwd=client,
        input=json.dumps(request),
        text=True,
        stdout=subprocess.PIPE,
        check=True,
    )
    second = json.loads(output.stdout)
    ready_ms = elapsed(start)
    tag = decode(first["call"])[2]
    if (
        second["reference"] != tag.hex()
        or second["call"][10:74] != tag.hex()
        or (second["opened"], second["version"]) != (30, 0)
    ):
        raise RuntimeError("incorrect incoming opening or reference")
    start = perf_counter_ns()
    rb = send(node, second["call"], relay)
    second_ms = elapsed(start)
    if int(rb["blockNumber"], 16) != int(ra["blockNumber"], 16) + 1:
        raise RuntimeError("expected consecutive local blocks")
    # Independently re-read both blocks and check every endpoint, including
    # C's initial zero credit and A's second zero credit.
    one = confirm(node, ra["transactionHash"], keys)
    two = confirm(node, rb["transactionHash"], keys)
    if one.root.hex() != second["root"] or two.previous != one.root:
        raise RuntimeError("wrong checkpoint")
    if not trial_id:
        controls(wallets[B], one, first, directory, views[B], secrets[B], check)
    for event, packet, sender, amount in [(one, first, A, 30), (two, second, B, 20)]:
        vector = bytes.fromhex(packet["notices"])
        if (
            len(vector) != BOX_BYTES * m
            or packet["call"] != event.call
            or decode(event.call)[1] != tuple(ids)
        ):
            raise RuntimeError("bad packet size or selection")
        for i in (A, B, C):
            outgoing = (packet["call"], amount) if i == sender else None
            wallets[i] = wallets[i].sync(event, vector, views[i], secrets[i], check, outgoing=outgoing)
    if [(w.balance, w.version) for w in wallets[1:4]] != [(70, 1), (10, 1), (20, 0)]:
        raise RuntimeError("incorrect final wallet openings")
    return dict(
        width=m,
        registry=n,
        trial=trial_id,
        first_block=int(ra["blockNumber"], 16),
        second_block=int(rb["blockNumber"], 16),
        first_tx=ra["transactionHash"],
        second_tx=rb["transactionHash"],
        reference=tag.hex(),
        first_root=one.root.hex(),
        second_root=two.root.hex(),
        incoming=second["opened"],
        final_a=wallets[A].balance,
        final_b=wallets[B].balance,
        final_c=wallets[C].balance,
        first_gas=int(ra["gasUsed"], 16),
        second_gas=int(rb["gasUsed"], 16),
        first_call_bytes=(len(first["call"]) - 2) // 2,
        second_call_bytes=(len(second["call"]) - 2) // 2,
        notice_bytes=len(second["notices"]) // 2,
        first_local_ms=first_ms,
        confirm_ms=second["confirm_ms"],
        update_ms=second["update_ms"],
        witness_ms=second["witness_ms"],
        prove_ms=second["prove_ms"],
        seal_ms=second["seal_ms"],
        ready_ms=ready_ms,
        second_local_ms=second_ms,
    )


def series(width, count):
    n = 2 * width
    funds = [100] * n
    funds[B] = funds[C] = 0
    secrets = [fresh() for _ in range(n)]
    views = [PrivateKey.generate() for _ in range(n)]
    directory = [bytes(key.public_key) for key in views]
    with tempfile.TemporaryDirectory(prefix="perc20-receive-") as tmp:
        base = Path(tmp)
        project = setup_noir(base, width, {})
        out = verifier(project, width)
        genesis = enroll(base / "enroll", secrets, funds)
        check = Checker(base / "check")
        with local_node() as node:
            install(node, [width], genesis, True, verifier_dir=lambda _: out)
            for k in range(count + 1):
                with node.checkpoint(), tempfile.TemporaryDirectory(dir=base) as work:
                    row = trial(
                        node,
                        project,
                        Path(work),
                        genesis,
                        funds,
                        secrets,
                        list(map(bytes, views)),
                        directory,
                        check,
                        k,
                    )
                    print(
                        f"width={width} trial={k} ready={row['ready_ms']} ms gas={row['second_gas']}",
                        flush=True,
                    )
                    if k:
                        yield row


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--sizes", nargs="+", type=int, choices=SIZES, default=SIZES)
    parser.add_argument("--trials", type=int, default=5)
    options = parser.parse_args()
    if options.trials < 1:
        parser.error("positive --trials required")
    run(FORGE, "build", CONTRACT, "--skip", "test", "--quiet", cwd=ROOT)
    rows = [row for m in options.sizes for row in series(m, options.trials)]
    options.csv.parent.mkdir(parents=True, exist_ok=True)
    write_csv(options.csv, rows)
