"""Synthetic overlapping account projections. All keys and randomness are public."""

from copy import deepcopy
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from test_private_transfer import (
    BB,
    FIXTURES,
    NARGO,
    PROJECT,
    ROOT,
    run,
    sample_fields,
    witness,
    write_creation_code,
)

OUT = FIXTURES / "overlap"
SIZES = (4, 8, 16, 32, 64, 128)
ZERO = bytes(32)


def word(i):
    return i.to_bytes(32, "big")


def folder(m):
    return OUT / f"m{m}"


def genesis(n):
    return ([5, 100, 100] + [5] * (n - 3), [0] * n, [[13 + i, 0] for i in range(n)])


def subset(state, ids):
    return tuple([column[i] for i in ids] for column in state)


def keys(ids):
    return [7 + i for i in ids]


def apply(state, case):
    _, ids, payer, payee, amount, coins = case
    funds, counts, randomness = deepcopy(state)
    if funds[payer] < amount:
        raise ValueError("unfunded test trace")
    funds[payer] -= amount
    funds[payee] += amount
    counts[payer] += 1
    for i, (r, s) in zip(ids, coins):
        randomness[i][0] += r
        randomness[i][1] += s
    return funds, counts, randomness


def cases(m):
    # Registry order E,A,B,C,D,F,G,H, then additional cover accounts.
    even, odd = list(range(8, 2 * m, 2)), list(range(9, 2 * m, 2))
    a = [1, 2, 3, 4] + even
    b = [0, 1, 5, 6] + odd
    c = [2, 3, 5, 7] + odd
    d = [0, 3, 4, 7] + even

    def payment(anchor, ids, payer, payee, amount, offset):
        base = 100000 * m + offset * 1000
        return anchor, ids, payer, payee, amount, [[base + 2 * j, base + 2 * j + 1] for j in range(m)]

    return dict(
        first=payment(None, a, 1, 3, 40, 1),
        pending=payment(None, c, 2, 5, 10, 2),
        conflict=payment(None, b, 1, 0, 75, 3),
        again=payment("first", b, 1, 0, 55, 4),
        forward=payment("first", d, 3, 7, 25, 5),
    )


def sample(project, state, ids):
    fields = sample_fields(project, subset(state, ids), keys(ids))
    return [b"".join(word(int(x, 0)) for x in fields[i : i + 10]) for i in range(0, len(fields), 10)]


def generate(m):
    out = folder(m)
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="perc20-overlap-") as directory:
        project = Path(directory)
        shutil.copy(PROJECT / "Nargo.toml", project)
        shutil.copytree(PROJECT / "src", project / "src")
        (project / "src/size.nr").write_text(f"pub(crate) global N: u32 = {m};\n")
        run(NARGO, "compile", cwd=project)
        circuit = "target/perc20_private_transfer.json"
        target = project / "target/evm"
        run(BB, "write_vk", "-b", circuit, "-o", target, "-t", "evm", cwd=project)
        contract = out / f"Overlap{m}HonkVerifier.sol"
        run(
            BB,
            "write_solidity_verifier",
            "-k",
            target / "vk",
            "-o",
            contract,
            "-t",
            "evm",
            "--optimized",
            cwd=project,
        )
        write_creation_code(contract.relative_to(ROOT), out / "verifier.bin")
        start = genesis(2 * m)
        snapshots = {None: start}
        for name, case in cases(m).items():
            anchor, ids, payer, payee, amount, coins = case
            state = snapshots[anchor]
            snapshots[name] = apply(state, case)
            witness(project, subset(state, ids), ids.index(payer), ids.index(payee), amount, coins, keys(ids))
            run(NARGO, "execute", name, "--force", cwd=project, stdout=subprocess.DEVNULL)
            output = out / name
            output.mkdir(exist_ok=True)
            before = time.perf_counter()
            run(
                BB,
                "prove",
                "-b",
                circuit,
                "-w",
                f"target/{name}.gz",
                "-k",
                target / "vk",
                "-o",
                output,
                "-t",
                "evm",
                "--verify",
                cwd=project,
            )
            elapsed = time.perf_counter() - before
            data = (output / "public_inputs").read_bytes()
            index = (2 + 10 * m) * 32
            tag = hashlib.blake2s(
                b"PERC20-SPEND-v01"
                + data[24:32]
                + data[44:64]
                + word(7 + payer)
                + state[1][payer].to_bytes(8, "big")
            ).digest()[:31]
            if len(data) != (3 + 18 * m) * 32 or data[index : index + 32] != b"\0" + tag:
                raise RuntimeError(f"unexpected tag or layout for {name}")
            (output / "seconds").write_text(f"{elapsed:.3f}")
            print(f"m={m} {name}: verified ({elapsed:.3f}s)", flush=True)
        for name, state in [("genesis", start), ("first", snapshots["first"])]:
            rows = sample(project, state, range(m)) + sample(project, state, range(m, 2 * m))
            (out / (name + ".bin")).write_bytes(b"".join(rows))
