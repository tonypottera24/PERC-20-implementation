"""A fresh process for the initially empty recipient. No harness state or other wallets."""

import json
from pathlib import Path
import sys
from time import perf_counter_ns

from benchmark_inbox import Anvil
from private_receipt import Opening
from receipt_client import Checker, confirm, elapsed, issue


def forward(
    port, txid, keys, directory, genesis_root, account, secret, viewing, notices, ids, receiver, payment
):
    # The next payment is a user instruction. The incoming amount is unknown here.
    node = Anvil(port)
    previous = Opening(31337, 0x1234, account, 0, 0, bytes.fromhex(genesis_root))
    check = Checker(Path("local"))
    start = perf_counter_ns()
    event = confirm(node, txid, [bytes.fromhex(k) for k in keys])
    confirmation = elapsed(start)
    start = perf_counter_ns()
    current = previous.sync(event, bytes.fromhex(notices), bytes.fromhex(viewing), secret, check)
    update = elapsed(start)
    result = issue(
        Path("prover"),
        current,
        secret,
        event.rows,
        ids,
        receiver,
        payment,
        [bytes.fromhex(k) for k in directory],
    )
    return dict(
        result,
        confirm_ms=confirmation,
        update_ms=update,
        opened=current.balance,
        version=current.version,
        reference=current.anchor.hex(),
        root=current.root.hex(),
    )


if __name__ == "__main__":
    json.dump(forward(**json.load(sys.stdin)), sys.stdout)
