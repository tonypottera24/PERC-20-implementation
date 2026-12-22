#!/usr/bin/env python3
"""Compare bounded history and holder-merged inbox transfers on an isolated Anvil chain."""

import argparse
from contextlib import contextmanager
import csv
import json
import os
import socket
from pathlib import Path
import subprocess
import tempfile
import time
from urllib.error import URLError
from urllib.request import Request, urlopen

from generate_window_fixtures import ROOT, TOOL_ROOT, generate_fixtures, run

ANVIL = TOOL_ROOT / "foundry/anvil"
CAST = TOOL_ROOT / "foundry/cast"
FORGE = TOOL_ROOT / "foundry/forge"
# Standard local Anvil development account, used only on this process's loopback node.
ANVIL_KEY = "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
DEPLOYER = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
ADAPTER = "0x0000000000000000000000000000000000001234"
SENDER = "0x0000000000000000000000000000000000001111"
RECEIVER = "0x0000000000000000000000000000000000002222"
TRANSFER = "transfer(address,bytes,bytes32[])"
INITIALIZE = "initializeGenesis(address,(uint256,uint256),((uint256,uint256),(uint256,uint256)))"
CREDITS = 16
SEED_AMOUNT = 8
DELAYS = (1, 2, 4, 8, 12, 16)
SCHEDULES = {
    "spaced": (4, 8, 12, 16),
    "regular": tuple(range(1, CREDITS + 1)),
    "bursty": (2,) * 8 + (10,) * 8,
}
POLICIES = (("k1", 1), ("k4", 4), ("k8", 8), ("k16", 16), ("inbox", None))


class RpcError(Exception):
    def __init__(self, rpc_error):
        super().__init__(str(rpc_error))
        self.data = rpc_error.get("data", "")


class Anvil:
    def __init__(self, port):
        self.url = f"http://127.0.0.1:{port}"

    def call(self, method, *params):
        body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params})
        request = Request(self.url, body.encode(), {"Content-Type": "application/json"})
        with urlopen(request, timeout=10) as response:
            payload = json.load(response)
        if "error" in payload:
            raise RpcError(payload["error"])
        return payload["result"]

    def transact(self, sender, calldata, *, success=True):
        tx = {"from": sender, "to": ADAPTER, "gas": hex(5_000_000), "data": calldata}
        transaction_hash = self.call("eth_sendTransaction", tx)
        for _ in range(100):
            receipt = self.call("eth_getTransactionReceipt", transaction_hash)
            if receipt is not None:
                break
            time.sleep(0.03)
        else:
            raise RuntimeError(f"No local receipt for transaction {transaction_hash}")
        if bool(int(receipt["status"], 16)) != success:
            status = receipt["status"]
            raise RuntimeError(f"Unexpected status {status} for transaction {transaction_hash}")
        return int(receipt["gasUsed"], 16)

    def accepts(self, calldata, rejection):
        try:
            result = self.call("eth_call", {"from": RECEIVER, "to": ADAPTER, "data": calldata}, "latest")
        except RpcError as exc:
            if not isinstance(exc.data, str) or not exc.data.startswith(rejection):
                raise
            return False
        if int(result, 16) != 1:
            raise RuntimeError(f"Unexpected probe result {result}")
        return True

    @contextmanager
    def checkpoint(self):
        snapshot = self.call("evm_snapshot")
        try:
            yield
        finally:
            if not self.call("evm_revert", snapshot):
                raise RuntimeError(f"Could not restore snapshot {snapshot}")

    def deploy(self, contract, *arguments):
        options = ["--constructor-args", *arguments] if arguments else []
        result = run(
            FORGE, "create", contract, "--root", ROOT, "--rpc-url", self.url,
            "--private-key", ANVIL_KEY, "--broadcast", "--json", *options,
            cwd=ROOT, stdout=subprocess.PIPE,
        )
        return json.loads(result.stdout)["deployedTo"]


def make_fixtures():
    """Each transfer uses synthetic, deterministic keys and openings."""
    rows = []
    sender_balance, sender_randomness, receiver_randomness = 100, 13, 0
    for step in range(CREDITS + 1):
        amount = SEED_AMOUNT if step == 0 else 1
        outgoing_randomness, incoming_randomness = -2 - step, 31 + step
        rows.append((
            f"credit_{step:02d}", 0x1111, 0x2222, step, step, 7, 17, amount,
            sender_balance, outgoing_randomness, incoming_randomness, sender_randomness,
        ))
        sender_balance -= amount
        sender_randomness -= outgoing_randomness
        receiver_randomness += incoming_randomness
        rows.append((
            f"old_{step:02d}", 0x2222, 0x1111, 0, step + 1, 17, 7, 1,
            SEED_AMOUNT + step, 71, 83, receiver_randomness,
        ))
        if step > 0:
            for policy, version in (("ring", step + 1), ("inbox", 2)):
                rows.append((
                    f"new_{policy}_{step:02d}", 0x2222, 0x1111, 0, version, 17, 7, SEED_AMOUNT + 1,
                    SEED_AMOUNT + step, 89, 97, receiver_randomness,
                ))
    return rows


def cast(*args):
    return run(CAST, *args, cwd=ROOT, stdout=subprocess.PIPE).stdout.strip()


def encode_fixture(directory, receiver):
    proof = "0x" + (directory / "proof").read_bytes().hex()
    inputs = (directory / "public_inputs").read_bytes()
    if len(inputs) != 23 * 32:
        raise ValueError(f"Unexpected verifier input length for {directory.name}")
    words = ["0x" + inputs[i:i+32].hex() for i in range(0, len(inputs), 32)]
    return cast("calldata", TRANSFER, receiver, proof, f"[{','.join(words)}]"), words


def install_adapter(rpc, verifier, capacity, credit_context):
    if capacity is None:
        deployed = rpc.deploy("solidity/src/PERC20InboxBaseline.sol:PERC20InboxBaseline", verifier)
    else:
        deployed = rpc.deploy(
            "solidity/src/PERC20OperationAdapter.sol:PERC20OperationAdapter",
            verifier, "0x" + "0" * 40, "(0,0)", "((0,0),(0,0))", str(capacity),
        )
    runtime = rpc.call("eth_getCode", deployed, "latest")
    rpc.call("anvil_setCode", ADAPTER, runtime)
    keys = (f"({credit_context[6]},{credit_context[7]})", f"({credit_context[8]},{credit_context[9]})")
    bound = f"(({credit_context[18]},{credit_context[19]}),({credit_context[20]},{credit_context[21]}))"
    rpc.transact(DEPLOYER, cast("calldata", INITIALIZE, SENDER, keys[0], bound))
    rpc.transact(RECEIVER, cast("calldata", "register((uint256,uint256))", keys[1]))


def measure_policy(rpc, policy, capacity, calldata, merge, rejection):
    rows = []
    incoming_gas = 0
    rpc.transact(SENDER, calldata["credit_00"])
    if capacity is None:
        rpc.transact(RECEIVER, merge)

    held = calldata["old_00"]
    for count in range(CREDITS + 1):
        if count:
            incoming_gas += rpc.transact(SENDER, calldata[f"credit_{count:02d}"])
        accepted = rpc.accepts(held, rejection)
        expected = capacity is None or count < capacity
        if accepted != expected:
            raise RuntimeError(f"Unexpected held proof result for {policy} at credit {count}")
        with rpc.checkpoint():
            funded_gas = rpc.transact(RECEIVER, held if accepted else calldata[f"old_{count:02d}"])
        stale_gas = 0
        if not accepted:
            with rpc.checkpoint():
                stale_gas = rpc.transact(RECEIVER, held, success=False)
                if rpc.transact(RECEIVER, calldata[f"old_{count:02d}"]) != funded_gas:
                    raise RuntimeError("Reverted submission changed successful retry gas")
        row = {
            "policy": policy, "credits": count, "held_accepted": int(accepted),
            "proofs_funded": 1 if accepted else 2, "credits_gas": incoming_gas,
            "funded_spend_gas": funded_gas,
            "stale_revert_gas": stale_gas,
            "funded_total_gas": incoming_gas + funded_gas,
            "funded_total_with_revert_gas": incoming_gas + funded_gas + stale_gas,
        }
        if count:
            kind = "inbox" if capacity is None else "ring"
            fresh = calldata[f"new_{kind}_{count:02d}"]
            stage_ready = rpc.accepts(fresh, rejection)
            if stage_ready != (capacity is not None):
                raise RuntimeError(f"Unexpected fresh-funds availability for {policy} at credit {count}")
            with rpc.checkpoint():
                merge_gas = rpc.transact(RECEIVER, merge) if capacity is None else 0
                if capacity is None:
                    if rpc.accepts(held, rejection) or not rpc.accepts(fresh, rejection):
                        raise RuntimeError("Merge must replace the spending version")
                new_spend = rpc.transact(RECEIVER, fresh)
            row.update({
                "fresh_ready_before_merge": int(stage_ready),
                "fresh_activation_transactions": int(capacity is None),
                "merge_gas": merge_gas, "fresh_spend_gas": new_spend,
                "fresh_total_gas": incoming_gas + merge_gas + new_spend,
            })
        rows.append(row)
    return rows


def write_csv(path, rows):
    with path.open("w", newline="") as output:
        fields = list(dict.fromkeys(key for row in rows for key in row))
        writer = csv.DictWriter(output, fieldnames=fields, lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


def replay_schedules(rows):
    lookup = {(row["policy"], row["credits"]): row for row in rows}
    return [
        {"workload": workload, "delay_ticks": delay, **lookup[policy, sum(t <= delay for t in arrivals)]}
        for workload, arrivals in SCHEDULES.items()
        for policy, _ in POLICIES
        for delay in DELAYS
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="directory for prefix and workload CSVs")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)

    run("bash", ROOT / "scripts/bootstrap_foundry.sh", cwd=ROOT)
    run("bash", ROOT / "scripts/generate_operation_fixtures.sh", "--verifier-only", cwd=ROOT)
    run(FORGE, "build", "--skip", "test", "--root", ROOT, "--quiet", cwd=ROOT)
    rejection = cast("sig", "BoundNotAdmissible()")
    merge = cast("calldata", "mergeInbox()")
    with tempfile.TemporaryDirectory(prefix="perc20-inbox-") as temp:
        fixtures = Path(temp) / "fixtures"
        make_rows = make_fixtures()
        generate_fixtures(make_rows, fixtures)
        calldata, contexts = {}, {}
        for row in make_rows:
            name = row[0]
            target = RECEIVER if row[2] == 0x2222 else SENDER
            calldata[name], contexts[name] = encode_fixture(fixtures / name, target)
        rows = []
        for policy, capacity in POLICIES:
            with socket.socket() as listener:
                listener.bind(("127.0.0.1", 0))
                port = listener.getsockname()[1]
            with (args.output / f"{policy}-anvil.log").open("w") as log, subprocess.Popen(
                [ANVIL, "--host", "127.0.0.1", "--port", str(port), "--chain-id", "31337",
                 "--hardfork", "cancun", "--silent"],
                cwd=ROOT, env={**os.environ, "RUST_LOG": "warn"}, stdout=log, stderr=subprocess.STDOUT,
            ) as process:
                try:
                    rpc = Anvil(port)
                    for _ in range(50):
                        if process.poll() is not None:
                            raise RuntimeError(f"Anvil failed to start for {policy}; see {log.name}")
                        try:
                            if int(rpc.call("eth_chainId"), 16) != 31337:
                                raise RuntimeError("Unexpected local chain ID")
                            break
                        except URLError:
                            time.sleep(0.1)
                    else:
                        raise RuntimeError("Anvil did not start")
                    verifier = rpc.deploy("noir/tricipher/target/evm/TriCipherVerifier.sol:HonkVerifier")
                    for account in (SENDER, RECEIVER):
                        rpc.call("anvil_impersonateAccount", account)
                        rpc.call("anvil_setBalance", account, hex(100 * 10**18))
                    install_adapter(rpc, verifier, capacity, contexts["credit_00"])
                    rows.extend(measure_policy(rpc, policy, capacity, calldata, merge, rejection))
                    print(f"{policy}: measured {CREDITS + 1} credit prefixes", flush=True)
                finally:
                    process.terminate()
    write_csv(args.output / "prefix_receipts.csv", rows)
    write_csv(args.output / "scheduled_workloads.csv", replay_schedules(rows))


if __name__ == "__main__":
    main()
