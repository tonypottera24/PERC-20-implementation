#!/usr/bin/env python3
"""Build real proofs for a synthetic credit trace using the pinned Noir tools."""

import csv
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "noir/tricipher"
OUT = ROOT / "solidity/fixtures/window"
TOOL_ROOT = Path(os.environ.get("PERC20_NOIR_TOOL_ROOT", str(ROOT / ".tools"))).resolve()
NARGO = TOOL_ROOT / "nargo/bin/nargo"
BB = TOOL_ROOT / "bb/bb"
# Synthetic keys and randomness only. Never copy this schedule into a wallet.
SCALAR_ORDER = (64323764613183177041862057485226039389 << 128) + 201385395114098847380338600778089168199
MASK = (1 << 128) - 1
TOTAL_CREDITS = 32


def scalar(value):
    value %= SCALAR_ORDER
    return f"EmbeddedCurveScalar {{ lo: {value & MASK}, hi: {value >> 128} }}"


def run(*args, cwd, **kwargs):
    return subprocess.run(args, cwd=cwd, check=True, text=True, **kwargs)


def generate():
    rows = []
    sender_balance = 100
    sender_randomness = 13
    receiver_balance = receiver_randomness = 0
    for index in range(TOTAL_CREDITS):
        # The four zero credits after credit 1 cancel pairwise in the receiver's ciphertext.
        amount = 0 if 1 <= index <= 4 else 1
        incoming_randomness = {1: 19, 2: -19, 3: 23, 4: -23}.get(index, 31 + index)
        outgoing_randomness = -1 - index
        rows.append((f"credit_{index + 1:02d}", 0x1111, 0x2222, index, index,
                     7, 17, amount, sender_balance, outgoing_randomness,
                     incoming_randomness, sender_randomness))
        sender_balance -= amount
        sender_randomness -= outgoing_randomness
        receiver_balance += amount
        receiver_randomness += incoming_randomness
        if index + 1 in (1, 5, TOTAL_CREDITS):
            rows.append((f"spend_{index + 1:02d}", 0x2222, 0x1111, 0, index + 1,
                         17, 7, 1, receiver_balance, 71, 83, receiver_randomness))
    return rows


def noir_test(rows):
    lines = [
        "fn print_fixture(ct: ElGamalCiphertext) {",
        "    println(ct.r.x); println(ct.r.y); println(ct.s.x); println(ct.s.y);",
        "}",
        "#[test]",
        "fn print_window_fixtures() {",
    ]
    for name, sender, receiver, nonce, snapshot, key1, key2, amount, bound, r1, r2, rb in rows:
        lines.extend([
            f'    println("{name}");',
            f"    let key_1 = fixed_base_scalar_mul(scalar_from_u64({key1}));",
            f"    let key_2 = fixed_base_scalar_mul(scalar_from_u64({key2}));",
            "    println(key_1.x); println(key_1.y); println(key_2.x); println(key_2.y);",
            f"    print_fixture(encrypt_for_test({amount}, {scalar(r1)}, key_1));",
            f"    print_fixture(encrypt_for_test({amount}, {scalar(r2)}, key_2));",
            f"    print_fixture(encrypt_for_test({bound}, {scalar(rb)}, key_1));",
            f"    println(context_digest(31337, 0x1234, OP_TRANSFER, {sender}, {receiver}, {nonce}, {snapshot}));",
        ])
    return "\n".join(lines + ["}"])


def witness(row, fields):
    _, sender, receiver, nonce, snapshot, key1, _, amount, bound, r1, r2, _ = row
    values = {
        "chain_id": 31337, "contract_address": 0x1234, "operation": 1,
        "sender": sender, "counterparty": receiver, "nonce": nonce, "snapshot_id": snapshot,
        "secret_key_1_low": key1, "secret_key_1_high": 0, "amount": amount, "bound": bound,
        "randomness_1_low": r1 % SCALAR_ORDER & MASK,
        "randomness_1_high": r1 % SCALAR_ORDER >> 128,
        "randomness_2_low": r2 % SCALAR_ORDER & MASK,
        "randomness_2_high": r2 % SCALAR_ORDER >> 128,
    }
    field_names = ["key_1_x", "key_1_y", "key_2_x", "key_2_y"]
    field_names.extend(f"{label}_{point}_{axis}"
                       for label in ("ciphertext_1", "ciphertext_2", "bound")
                       for point in ("r", "s") for axis in ("x", "y"))
    field_names.append("context_digest_witness")
    if len(fields) != len(field_names):
        raise ValueError(f"Incorrect field count for {row[0]}")
    values.update(zip(field_names, fields))
    return "\n".join(f'{name} = "{value}"' for name, value in values.items()) + "\n"


def prove(project, name, verification_key, output):
    start = time.perf_counter()
    run(NARGO, "execute", name, "--force", cwd=project, stdout=subprocess.DEVNULL)
    witnessed = time.perf_counter()
    run(BB, "prove", "-b", "target/perc20_tricipher.json", "-w", f"target/{name}.gz",
        "-k", verification_key, "-o", output, "-t", "evm", "--verify",
        cwd=project, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return (witnessed - start) * 1000, (time.perf_counter() - witnessed) * 1000


def time_refreshes(project, rows, records, verification_key, csv_path):
    candidates = {row[0]: row for row in rows if row[0] in ("spend_01", "spend_32")}
    timed_output = project / "timed"
    timed_output.mkdir()
    with csv_path.open("w", newline="") as file:
        writer = csv.writer(file)
        writer.writerow(("trial", "proof", "witness_ms", "prove_verify_ms", "total_ms"))
        for trial in range(1, 31):
            for name, row in candidates.items():
                (project / "Prover.toml").write_text(witness(row, records[name]))
                witnessed, proved = prove(project, name, verification_key, timed_output)
                writer.writerow((trial, name, f"{witnessed:.3f}", f"{proved:.3f}", f"{witnessed + proved:.3f}"))


def generate_fixtures(rows, output_dir, timing_path=None):
    names = {row[0] for row in rows}
    verification_key = PROJECT / "target/evm/vk"
    if not verification_key.is_file():
        run("bash", ROOT / "scripts/generate_operation_fixtures.sh", "--verifier-only", cwd=ROOT)

    with tempfile.TemporaryDirectory(prefix="perc20-window-") as temp_dir:
        project = Path(temp_dir)
        shutil.copy(PROJECT / "Nargo.toml", project)
        (project / "src").mkdir()
        source = (PROJECT / "src/main.nr").read_text()
        (project / "src/main.nr").write_text(source + "\n" + noir_test(rows))
        result = run(NARGO, "test", "--show-output", "print_window_fixtures",
                     cwd=project, stdout=subprocess.PIPE)
        records = {}
        line_name = None
        for line in result.stdout.splitlines():
            line = line.strip().strip('"')
            if line in names:
                records[line] = []
            elif line_name is not None and re.fullmatch(r"0x[0-9a-fA-F]+|\d+", line):
                records[line_name].append(line)
                continue
            else:
                continue
            line_name = line

        if records.keys() != names:
            raise RuntimeError(f"Noir fixture output is missing: {sorted(names - records.keys())}")
        (project / "src/main.nr").write_text(source)
        run(NARGO, "compile", cwd=project)
        for row in rows:
            name = row[0]
            directory = output_dir / name
            directory.mkdir(parents=True, exist_ok=True)
            (project / "Prover.toml").write_text(witness(row, records[name]))
            prove(project, name, verification_key, directory)
        if timing_path:
            time_refreshes(project, rows, records, verification_key, Path(timing_path).resolve())
        print(f"Generated and verified {len(rows)} fixtures in {output_dir}")


def main():
    generate_fixtures(generate(), OUT, os.environ.get("PERC20_PROOF_TIMINGS"))


if __name__ == "__main__":
    main()
