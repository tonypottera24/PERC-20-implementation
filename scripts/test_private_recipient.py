#!/usr/bin/env python3
"""Generate real private-recipient proofs and exercise the Solidity entry point."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from generate_window_fixtures import BB, NARGO, ROOT, TOOL_ROOT, run

PROJECT = ROOT / "noir/private_recipient"
FIXTURES = ROOT / "solidity/fixtures/private_recipient"
FORGE = TOOL_ROOT / "foundry/forge"
CASES = ("first", "last", "forward")
INPUTS = (
    ("chain_id", ()), ("contract_address", ()), ("sender", ()), ("nonce", ()), ("snapshot_id", ()),
    ("sender_key", (2,)), ("debit", (4,)), ("bound_ciphertext", (4,)), ("candidates", (4,)),
    ("candidate_keys", (4, 2)), ("credits", (4, 4)), ("sender_secret", (2,)),
    ("recipient", ()), ("amount", ()), ("bound", ()), ("debit_randomness", (2,)),
    ("credit_randomness", (4, 2)), ("context_digest_witness", ()),
)


def toml_value(values, shape):
    if not shape:
        return f'"{next(values)}"'
    return "[" + ", ".join(toml_value(values, shape[1:]) for _ in range(shape[0])) + "]"


def parse_fixture(output, name):
    lines = output.splitlines()
    start = lines.index(f"fixture:{name}") + 1
    values = []
    for line in lines[start:]:
        if not re.fullmatch(r"0x[0-9a-fA-F]+|[0-9]+", line.strip()):
            break
        values.append(line.strip())
    if len(values) != 59:
        raise ValueError(f"{name}: expected 59 fixture fields, got {len(values)}")
    iterator = iter(values)
    return "\n".join(f"{field} = {toml_value(iterator, shape)}" for field, shape in INPUTS) + "\n"


def write_creation_code(source, destination):
    run(FORGE, "build", source, "--skip", "test", "--quiet", cwd=ROOT)
    artifact = ROOT / "solidity/out" / source.name / "HonkVerifier.json"
    bytecode = json.loads(artifact.read_text())["bytecode"]["object"]
    destination.write_bytes(bytes.fromhex(bytecode.removeprefix("0x")))


def generate():
    FIXTURES.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="perc20-private-recipient-") as directory:
        project = Path(directory)
        shutil.copy(PROJECT / "Nargo.toml", project)
        shutil.copytree(PROJECT / "src", project / "src")
        run(NARGO, "test", cwd=project)
        run(NARGO, "compile", cwd=project)
        circuit = "target/perc20_private_recipient.json"
        target = project / "target/evm"
        run(BB, "write_vk", "-b", circuit, "-o", target, "-t", "evm", cwd=project)
        contract = FIXTURES / "RecipientHonkVerifier.sol"
        run(BB, "write_solidity_verifier", "-k", target / "vk", "-o", contract, "-t", "evm",
            "--optimized", cwd=project)
        write_creation_code(contract.relative_to(ROOT), FIXTURES / "recipient_verifier.bin")
        for name in CASES:
            result = run(NARGO, "test", "--show-output", f"emits_{name}_fixture", cwd=project,
                         stdout=subprocess.PIPE)
            (project / "Prover.toml").write_text(parse_fixture(result.stdout, name))
            run(NARGO, "execute", name, "--force", cwd=project)
            output = FIXTURES / name
            output.mkdir(exist_ok=True)
            run(BB, "prove", "-b", circuit, "-w", f"target/{name}.gz", "-k", target / "vk",
                "-o", output, "-t", "evm", "--verify", cwd=project)
            if (output / "public_inputs").stat().st_size != 43 * 32:
                raise RuntimeError(f"{name}: unexpected proof input layout")
    run("bash", ROOT / "scripts/generate_operation_fixtures.sh", "--verifier-only", cwd=ROOT)
    write_creation_code(Path("noir/tricipher/target/evm/TriCipherVerifier.sol"),
                        FIXTURES / "transfer_verifier.bin")


if __name__ == "__main__":
    if not FORGE.is_file():
        run("bash", ROOT / "scripts/bootstrap_foundry.sh", cwd=ROOT)
    if not NARGO.is_file() or not BB.is_file():
        run("bash", ROOT / "scripts/bootstrap_noir.sh", cwd=ROOT)
    generate()
    run(
        FORGE, "test", "--skip", "TriCipherVerifier.t.sol", "--skip", "EncryptedLeqVerifier.t.sol",
        "--match-contract", "PERC20PrivateRecipientTest", "-vvv", cwd=ROOT,
    )
