"""Build the base, reusable step and EVM finalizer from the same payment relation."""

from dataclasses import dataclass
import json
import shutil
import subprocess
from time import perf_counter_ns

from benchmark_private_log import (
    BB,
    BYTECODE,
    NARGO,
    ROOT,
    ms,
    run,
    write_creation_code,
)
from log_wallet import SOURCE, inputs

TEMPLATES = SOURCE / "recursive"
DOMAIN = ("chain", "pool", "registry")
ANCHOR = DOMAIN + ("height", "prefix")
EMPTY_FAMILY = [0] * 116


def words(data, count):
    if len(data) != count * 32:
        raise ValueError(f"expected {count} field elements, got {len(data)} bytes")
    return [int.from_bytes(data[i : i + 32], "big") for i in range(0, len(data), 32)]


def family_key(folder):
    return words((folder / "vk").read_bytes(), 115) + words(
        (folder / "vk_hash").read_bytes(), 1
    )


def program(stage, base=None, step=None):
    # Call the original segmented circuit as a private function. Only the
    # wrapper changes visibility, pins keys and checks the predecessor.
    original = (SOURCE / "src/main.nr").read_text()
    helpers, main = original.split("fn main(")
    signature, body = main.split(") -> pub ")
    private = signature.replace(": pub ", ": ")
    params = [
        line.strip().split(": ")[0] for line in private.splitlines() if line.strip()
    ]
    call = "segment(" + ", ".join(params) + ")"
    source = helpers + "fn segment(" + private + ") -> " + body
    visible = ANCHOR if stage == "final" else ANCHOR + ("after",)
    entry = private
    for name in visible:
        entry = entry.replace(f"    {name}: ", f"    {name}: pub ")
    result = ""
    if stage != "final":
        entry += "    family: pub [Field; 115],\n    family_hash: pub Field,\n"
    else:
        result = " -> pub " + body.split(" {", 1)[0]
    if stage != "base":
        entry += "    verify_key: [Field; 115],\n    proof: [Field; 458],\n"
        source += (TEMPLATES / "predecessor.nr").read_text()
    source += "fn main(" + entry + ")" + result + " {\n"
    source += (TEMPLATES / (stage + ".nr")).read_text() + "}\n"
    for label, key in [("BASE", base), ("STEP", step)]:
        if key:
            source = source.replace(label + "_KEY", str(key[:-1])).replace(
                label + "_HASH", str(key[-1])
            )
    return source.replace("SEGMENT_CALL", call)


def compile_family(root, profile):
    """Use only fresh, locally compiled keys. No VK comes from a payment."""
    keys, sizes = [], {}
    for stage in ("base", "step", "final"):
        p = root / stage
        (p / "src").mkdir(parents=True)
        shutil.copy(SOURCE / "Nargo.toml", p)
        shutil.copy(profile / "src/size.nr", p / "src")
        (p / "src/main.nr").write_text(program(stage, *keys))
        run(NARGO, "compile", cwd=p)
        target = "evm" if stage == "final" else "noir-recursive"
        args = ["-b", BYTECODE, "-t", target]
        gates = run(BB, "gates", *args, cwd=p, stdout=subprocess.PIPE)
        sizes[stage] = json.loads(gates.stdout)["functions"][0]["circuit_size"]
        run(BB, "write_vk", *args, "-o", "target/key", cwd=p)
        if stage != "final":
            keys.append(family_key(p / "target/key"))
    return sizes


def verifier(root):
    out = ROOT / "solidity/out/log/recursive"
    out.mkdir(parents=True, exist_ok=True)
    source = out / "RecursiveLogVerifier.sol"
    run(
        BB,
        "write_solidity_verifier",
        "-k",
        "target/key/vk",
        "-t",
        "evm",
        "--optimized",
        "-o",
        source,
        cwd=root / "final",
    )
    write_creation_code(source.relative_to(ROOT), out / "verifier.bin")
    return (out / "verifier.bin").read_bytes()


def prove(root, stage, args):
    p = root / stage
    inputs(p / "Prover.toml", args)
    start = perf_counter_ns()
    run(NARGO, "execute", "call", cwd=p, stdout=subprocess.DEVNULL)
    witness = ms(start)
    start = perf_counter_ns()
    target = "evm" if stage == "final" else "noir-recursive"
    run(
        BB,
        "prove",
        "-b",
        BYTECODE,
        "-w",
        "target/call.gz",
        "-k",
        "target/key/vk",
        "-o",
        "target/bench",
        "-t",
        target,
        cwd=p,
    )
    proving = ms(start)
    out = p / "target/bench"
    run(
        BB,
        "verify",
        "-k",
        "target/key/vk",
        "-p",
        out / "proof",
        "-i",
        out / "public_inputs",
        "-t",
        target,
        cwd=p,
    )
    return (
        (out / "proof").read_bytes(),
        (out / "public_inputs").read_bytes(),
        witness,
        proving,
    )


@dataclass(frozen=True, repr=False)
class Checkpoint:
    """Private wallet state. Never publish inner statements, proofs or blinds."""

    domain: tuple
    payer: int
    height: int
    prefix: int
    link: int
    blind: int
    proof: list

    def fits(self, part):
        return (
            self.domain == tuple(part[k] for k in DOMAIN)
            and self.payer == part["payer"]
            and self.height == part["start"]
            and self.prefix == part["prior"]
        )


class Prover:
    """One locally compiled family, up to two private checkpoints per wallet."""

    def __init__(self, root):
        self.root = root
        self.base = family_key(root / "base/target/key")
        self.step = family_key(root / "step/target/key")
        self.cache = {}

    def _connect(self, args, previous):
        part = args.copy()
        if previous is None:
            if part["start"] != 0:
                raise ValueError("missing prefix")
        else:
            if not previous.fits(part):
                raise ValueError("discontinuous prefix")
            key = self.base if part["start"] == len(part["tags"]) else self.step
            part.update(
                before=previous.link,
                old_blind=previous.blind,
                verify_key=key[:-1],
                proof=previous.proof,
            )
        return part

    def extend(self, args, previous):
        part = self._connect(args, previous)
        family = self.step if previous else EMPTY_FAMILY
        part.update(family=family[:-1], family_hash=family[-1])
        proof, data, w, elapsed = prove(self.root, "step" if previous else "base", part)
        if words(data, 122) != [part[k] for k in ANCHOR + ("after",)] + family:
            raise RuntimeError("prefix statement mismatch")
        checkpoint = Checkpoint(
            tuple(part[k] for k in DOMAIN),
            part["payer"],
            part["height"],
            part["prefix"],
            part["after"],
            part["new_blind"],
            words(proof, 458),
        )
        return checkpoint, w, elapsed

    def finish(self, args, previous):
        part = self._connect(args, previous)
        proof, data, w, elapsed = prove(self.root, "final", part)
        if words(data, 11)[:5] != [part[k] for k in ANCHOR]:
            raise RuntimeError("final statement mismatch")
        return proof, data, w, elapsed

    def compress(self, parts, cold=False):
        if len(parts) < 2:
            raise ValueError("use a direct proof for one segment")
        key = tuple(parts[0][k] for k in (*DOMAIN, "payer"))
        # Always regenerate the proof directly consumed by the finalizer.
        # At the same stride this needs the penultimate checkpoint. Across
        # a transition to the next stride it can use the last checkpoint.
        candidates = () if cold else self.cache.get(key, ())
        previous, skip = self.resume_point(candidates, parts)
        times = dict(reused=skip, prefix_witness_ms=0, prefix_prove_ms=0)
        for j in range(skip, len(parts)):
            if j == len(parts) - 1:
                proof, data, w, elapsed = self.finish(parts[j], previous)
                times.update(final_witness_ms=w, final_prove_ms=elapsed)
                return proof, data, times
            parent = previous
            previous, w, elapsed = self.extend(parts[j], previous)
            times["prefix_witness_ms"] = round(times["prefix_witness_ms"] + w, 3)
            times["prefix_prove_ms"] = round(times["prefix_prove_ms"] + elapsed, 3)
            self.cache[key] = (previous, parent) if parent else (previous,)

    @staticmethod
    def resume_point(candidates, parts):
        for c in candidates:
            for j in range(1, len(parts) - 1):
                if c.fits(parts[j]):
                    return c, j
        return None, 0
