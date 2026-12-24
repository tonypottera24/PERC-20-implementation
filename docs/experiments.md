# Running local experiments

Run the commands from the repository root in a fresh checkout. Use only
local test accounts. Some commands generate new fixtures and verifier
contracts. Keep the archived measurements in `benchmarks/` unchanged.

To inspect the recorded results without running a prover, start with the
[reproduction guide](../REPRODUCE.md). For fresh measurements, install the
[pinned toolchain](../TOOLCHAIN.md). The bootstrap scripts use `.tools/`.

```bash
./scripts/bootstrap_noir.sh
./scripts/bootstrap_foundry.sh
export PYTHONDONTWRITEBYTECODE=1
```

## Recursive log and wallets

The [log protocol](private-log.md) records transfers without publishing a
list of candidate accounts. A wallet scans the log to find its own credits
and debits. It can keep a proof of an earlier prefix and process only the
new events at the next update. A wallet starting from scratch scans the
whole history.

Choose a workload below. Each guide distinguishes archived measurements
from fresh runs and lists the dependencies for its commands. Run the
experiments sequentially because some generate verifiers in the same paths.

| Question | Experiment |
| --- | --- |
| What does the first payment cost after 16 transfers? | [Recursive log and Anonymous Zether](../benchmarks/private-log/online.md) |
| How does the contract verify multiple segments? | [Single-segment and recursive settlement](../benchmarks/private-log/README.md) |
| How much work can a wallet reuse? | [Incremental updates and restarts](../benchmarks/private-log/incremental.md) |
| How do candidate lists and the log compare on the same payments? | [Matched wallets](../benchmarks/private-log/matched-wallets.md) |
| What happens if a wallet postpones proof generation? | [Deferred updates](../benchmarks/private-log/deferred/README.md) and [limits on lag](../benchmarks/private-log/lag/README.md) |

## Transfers and allowances with public addresses

The [operation adapter](../solidity/src/PERC20OperationAdapter.sol)
checks the operation context and nonce, updates encrypted balances and
allowances, and retains earlier balances for pending payments. In the
two-party `transferFrom` operation, the caller receives the funds.
The [contract guide](../solidity/README.md) gives the public inputs,
history rules and limits on deployment.

The [comparison circuit](../noir/encrypted_leq/src/main.nr) checks
whether an encrypted 64-bit amount fits within an encrypted balance.
The [combined circuit](../noir/tricipher/src/main.nr) also checks that
two ciphertexts encrypt the same amount under different keys. It binds
the proof to the chain, contract, operation, sender, counterparty and
nonce. Both circuits use Noir and Barretenberg UltraHonk.

```bash
./scripts/test_encrypted_leq.sh
./scripts/test_solidity_verifier.sh
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_encrypted_leq.sh
./scripts/test_tricipher.sh
./scripts/test_tricipher_verifier.sh
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_tricipher.sh
./scripts/generate_operation_fixtures.sh
./scripts/test_operations.sh
./scripts/benchmark_operations.sh
bash scripts/benchmark_window.sh
python3 scripts/benchmark_inbox.py solidity/out/inbox-benchmark
```

The [retention experiment](../benchmarks/2026-12-01-macos-m5-window/README.md)
tracks pending payments over 32 incoming transfers. The
[inbox experiment](../benchmarks/2026-12-01-macos-m5-inbox/README.md)
compares the history policy with an inbox that the account holder merges.

## Private recipient experiment

This experiment hides the recipient among a public set of candidates
while keeping the payer visible. Run the proof and EVM checks together.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_recipient.py

The [Solidity guide](../solidity/README.md) describes the candidate set, public metadata, privacy
assumptions, and the effect of cover updates on snapshot expiry.

## Relayed transfers with two hidden roles

The prototype uses a separate ledger with 4, 8 or 16 fixed public keys. A public relayer
submits a transfer. The circuit selects the payer and recipient privately.
Each member receives an encrypted balance change and an encrypted change
to its outgoing counter. An accepted tag commits the live post-state in
one new mapping slot. The ledger can authenticate older snapshots after
arbitrary other-payer activity. This costs unbounded storage over time.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_transfer.py --all
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_private_transfer.py --all --reuse solidity/out/pool.csv
    (cd lean && lake build)

The first command specializes a temporary copy of the circuit for each
size, builds its verifier, verifies 19 proofs and runs integration tests.
Omit `--all` from both commands for the four-member experiment alone.
The second reuses those proofs on an isolated Anvil node. Omit `--reuse` to
regenerate them. See [settlement and assumptions](../solidity/README.md),
[the formal model](../lean/README.md) and [the receipt schedules](../benchmarks/private-transfer/README.md).
The ledger supports transfers only. It uses public test keys and deterministic fixtures.

## Overlapping sets in one registry

Each payment can select a different ordered subset. A single account has
one encrypted balance and one encrypted outgoing version in the registry.
The same tag prevents a second debit across sets, even if local positions
or verifier widths differ. Public sets and equal tags can reveal the payer
when competing packets share only one possible account.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_overlap.py solidity/out/overlap.csv

The [overlap benchmark](../benchmarks/overlap/README.md) tests widths
4 through 128. It checks all 88 outcomes against reconstructed roots
and measures the initialization cost of preallocating counter storage.
See [contract details](../solidity/README.md) and [Lean scope](../lean/README.md).

## Comparison with Anonymous Zether

The [matched transfer benchmark](../benchmarks/anonymous-zether/README.md)
runs the archived Anonymous Zether prover and contracts beside the group
transfer on a local Cancun EVM. It reports receipt gas, serialized proof
and call sizes, and client times for 4, 8 and 16 members. Its dedicated
comparison driver fetches a pinned upstream revision and installs its
locked npm dependencies in a temporary directory.

The same pinned AZ implementation is also compared with the shared
registry, using two payments with overlapping candidate sets. Generate
the overlap fixtures first. Both systems use the same initial balances
and membership. The local comparison allows enough gas to measure calls
above the 2^24 budget. The records include an additional unmasked
counter control.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_overlap_zether.py solidity/out/matched-overlap.csv

## Candidate lists and wallet policies

The [set disclosure experiment](../benchmarks/set-privacy/README.md)
checks all 105 alternative list and recipient choices in an eight-account
example against the EVM. It gives separate exact calculations for
unchanged retries, changing only the covers, independently choosing
the recipient and unequal payment activity. All accounts are synthetic.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_set_privacy.py
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_set_privacy.py solidity/out/sets

## Keeping the same list while a payment is pending

The [local wallet outbox](../scripts/private_wallet.py) records a packet before
it goes to a relay. It refuses a different list for the same outgoing
version. A pending user can stop retries or explicitly compete on the same
list. A separate verifier accepts a cancellation that advances the version
without moving funds. Any earlier packet may win until settlement.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_wallet.py
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_wallet.py solidity/out/sets/wallet.csv

The [reproduction notes](../benchmarks/set-privacy/README.md) document the
six delivery orders, trust assumptions, recipient restrictions and exact
scope of the single-guess calculation. This experiment uses a new registry.

## Conditional relay simulation

The [simulation argument](../docs/relay-simulation.md) specifies the private
interface, passive disclosures, one shared verifier family and each term
in the distinguishing bound. The [six-verifier experiment](../benchmarks/relay/README.md)
checks 288 deliveries in one registry. To reuse the complete overlap fixtures:

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_relay.py
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_relay.py solidity/out/relay --reuse

Omit `--reuse` to regenerate all six widths. The concrete tag assumption
and joint proof simulation are open. The local runs check execution.

## Spending an incoming credit

The [recipient experiment](../benchmarks/receipt/README.md) uses full-width
random secrets and fresh coins. An initially empty wallet starts a new
process after the first receipt. It checks its notification against the
settled changes and both live ciphertexts, then proves a new payment.
The contract and the payment circuit are unchanged. See the
[notification assumptions](../docs/relay-simulation.md#visible-notices)
and the [Lean model](../lean/README.md#recipient-openings).

    python3 -m venv .tools/receipt
    .tools/receipt/bin/python -m pip install -r scripts/requirements-receipt.txt
    .tools/receipt/bin/python scripts/test_receipt.py
    .tools/receipt/bin/python scripts/benchmark_receipt.py solidity/out/receipt.csv

## Issuance, cancellation and passive disclosures

With the same receipt environment, run the [mixed session](../benchmarks/relay/README.md#payments-and-cancellation-with-notices)
and the [two-packet calculation](../benchmarks/set-privacy/README.md#known-receive-only-keys).

    .tools/receipt/bin/python scripts/benchmark_session.py solidity/out/session
    python3 scripts/test_passive_privacy.py
    python3 scripts/passive_privacy.py solidity/out/passive.csv

The first experiment compares the private ledger, public label replay
and EVM decisions across 48 schedules. The calculation separately
predicts optimal single guesses for both roles when the observer has
designated receive-only keys. The [Lean session proofs](../lean/README.md#adaptive-wallet-sessions)
cover abstract histories and count the encryption challenges.
