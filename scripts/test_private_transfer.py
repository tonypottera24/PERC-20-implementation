#!/usr/bin/env python3
"""Build synthetic fixed-group transfers, verify real UltraHonk proofs, then run EVM tests."""

from copy import deepcopy
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from generate_window_fixtures import BB, NARGO, ROOT, run
from test_private_recipient import FORGE, write_creation_code

PROJECT = ROOT / "noir/private_transfer"
FIXTURES = ROOT / "solidity/fixtures/private_transfer"
SIZES = (4, 8, 16)
KEYS = [7, 17, 23, 29, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73, 79, 83]  # Public, reproducible test material only.
CHAIN, POOL = 31337, 0x1234


def spend_tag(index, version):
    data = (b"PERC20-SPEND-v01" + CHAIN.to_bytes(8, "big") + POOL.to_bytes(20, "big")
            + KEYS[index].to_bytes(32, "big") + version.to_bytes(8, "big"))
    return hashlib.blake2s(data).digest()[:31].rjust(32, b"\0")


def folder(n):
    if n not in SIZES:
        raise ValueError(f"Unsupported group size: {n}")
    return FIXTURES if n == 4 else FIXTURES / f"n{n}"


def trace(n=4):
    genesis = ([100, 100] + [5] * (n - 2), [0] * n,
               [[13, 0], [19, 0], [31, 0], [37, 0]] + [[90+i, 0] for i in range(4, n)])
    cases = {}

    def transfer(name, state, payer, payee, amount):
        start = 1000 + 2 * n * len(cases)
        coins = [[start + 2 * i, start + 2 * i + 1] for i in range(n)]
        cases[name] = (state, payer, payee, amount, coins)
        funds, counts, randomness = deepcopy(state)
        funds[payer] -= amount
        funds[payee] += amount
        counts[payer] += 1
        for i in range(n):
            for j in range(2):
                randomness[i][j] += coins[i][j]
        return funds, counts, randomness

    first = transfer("first", genesis, 0, 2, 40)
    transfer("other_payer", genesis, 1, 2, 40)
    transfer("other_payee", genesis, 0, 3, 40)
    transfer("conflict", genesis, 0, 1, 75)
    transfer("forward", first, 2, 3, 25)
    transfer("again", first, 0, 1, 55)
    credit = transfer("credit", genesis, 1, 0, 10)
    transfer("all_funds", credit, 0, 3, 110)
    state = genesis
    for count in range(1, 9):
        state = transfer(f"cover{count}", state, 1, 3, 1)
    transfer("later_conflict", state, 0, 3, 80)
    # Exercise the highest index as both payer and recipient.
    tail = transfer("tail", genesis, n - 1, n - 2, 4)
    transfer("back", tail, n - 2, n - 1, 8)
    return cases


def sample_fields(project, state, secrets):
    funds, counts, randomness = state
    n = len(funds)
    # Reconstruct public ciphertexts with Noir's group arithmetic.
    source = f"""
#[test]
fn export_state() {{
    let (keys, state) = tests::sample({secrets}, {funds}, {counts}, {randomness});
    for i in 0..{n} {{
        for j in 0..2 {{ println(keys[i][j]); }}
        for j in 0..8 {{ println(state[i][j]); }}
    }}
}}
"""
    (project / "src/main.nr").write_text((PROJECT / "src/main.nr").read_text() + source)
    result = run(NARGO, "test", "--show-output", "export_state", cwd=project, stdout=subprocess.PIPE)
    fields = [line.strip() for line in result.stdout.splitlines() if re.fullmatch(r"0x[0-9a-fA-F]+|[0-9]+", line.strip())]
    if len(fields) != 10 * n:
        raise ValueError(result.stdout)
    shutil.copy(PROJECT / "src/main.nr", project / "src/main.nr")
    return fields


def witness(project, state, payer, payee, amount, coins, secrets=None):
    funds, counts, _ = state
    n = len(funds)
    if secrets is None:
        secrets = KEYS[:n]
    fields = sample_fields(project, state, secrets)
    keys = [fields[i:i+2] for i in range(0, 10 * n, 10)]
    snapshot = [fields[i+2:i+10] for i in range(0, 10 * n, 10)]
    args = dict(chain=CHAIN, pool=POOL, keys=keys, snapshot=snapshot, payer=payer, payee=payee,
                secret=[secrets[payer], 0], balance=funds[payer], version=counts[payer], amount=amount,
                coins=[[[r, 0], [s, 0]] for r, s in coins])
    (project / "Prover.toml").write_text("".join(f"{k} = {v}\n" for k, v in args.items()))


def generate(n=4):
    fixtures = folder(n)
    fixtures.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="perc20-private-transfer-") as directory:
        project = Path(directory)
        shutil.copy(PROJECT / "Nargo.toml", project)
        shutil.copytree(PROJECT / "src", project / "src")
        (project / "src/size.nr").write_text(f"pub(crate) global N: u32 = {n};\n")
        run(NARGO, "test", cwd=project)
        run(NARGO, "compile", cwd=project)
        circuit = "target/perc20_private_transfer.json"
        target = project / "target/evm"
        run(BB, "write_vk", "-b", circuit, "-o", target, "-t", "evm", cwd=project)
        contract = fixtures / f"Pool{n}HonkVerifier.sol"
        run(BB, "write_solidity_verifier", "-k", target / "vk", "-o", contract, "-t", "evm",
            "--optimized", cwd=project)
        write_creation_code(contract.relative_to(ROOT), fixtures / "verifier.bin")
        for name, args in trace(n).items():
            witness(project, *args)
            run(NARGO, "execute", name, "--force", cwd=project, stdout=subprocess.DEVNULL)
            output = fixtures / name
            output.mkdir(exist_ok=True)
            run(BB, "prove", "-b", circuit, "-w", f"target/{name}.gz", "-k", target / "vk",
                "-o", output, "-t", "evm", "--verify", cwd=project)
            words = (output / "public_inputs").read_bytes()
            tag = 2 + 10*n
            if len(words) != (3 + 18*n)*32 or words[tag*32:(tag+1)*32] != spend_tag(args[1], args[0][1][args[1]]):
                raise RuntimeError(f"{name}: unexpected statement layout or BLAKE2s tag")
            print(f"{name}: verified", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--all", action="store_true", help="generate and test all three proof sizes")
    options = parser.parse_args()
    if not FORGE.is_file():
        run("bash", ROOT / "scripts/bootstrap_foundry.sh", cwd=ROOT)
    if not NARGO.is_file() or not BB.is_file():
        run("bash", ROOT / "scripts/bootstrap_noir.sh", cwd=ROOT)
    for n in SIZES if options.all else (4,):
        generate(n)
    pattern = "PERC20(PrivateTransfer|PoolSize)Test" if options.all else "PERC20PrivateTransferTest"
    run(FORGE, "test", "--skip", "TriCipherVerifier.t.sol", "--skip", "EncryptedLeqVerifier.t.sol",
        "--skip", "PERC20OperationAdapter.t.sol", "--match-contract", pattern, "-vvv", cwd=ROOT)
