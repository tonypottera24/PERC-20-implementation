# PERC-20 reference implementation

See the [reproduction guide](REPRODUCE.md) for the mapping from the
journal and supplementary tables to the measurements and Lean proofs.
The public-endpoint adapter restricts allowance withdrawals to the caller.
The list design and recursive log are separate transfer-only ledgers.

## Account transfers without public lists

The [log protocol](docs/private-log.md) appends one proof-bound record
per transfer. A wallet proves both directory paths privately and scans
the confirmed log for its own debits and credits. Blinded commitments
link consecutive proof segments. The transaction discloses its reference
height and tag equality. Version retries remain linkable. The recursive
adapter verifies one proof per settlement. A synchronized
[wallet](scripts/incremental_log.py) decodes only new events. It retains one private prefix proof and at most two strides of
recent history. Cold synchronization still processes the full log.
A [deferred wallet](scripts/deferred_log.py) can display credits without
producing prefix proofs. Its next refresh rereads the gap. The
[return-to-payment study](benchmarks/private-log/deferred/README.md)
separates idle savings, background work and time to the next payment.
A [lag limit](docs/private-log.md#limiting-replay-before-payment)
bounds the remaining reads and checkpoint proofs at a processed head.
The [matched study](benchmarks/private-log/lag/README.md) measures five
limits on the same 1,024 events. Run `python3 scripts/report_lag.py`
to recompute the results from the CSV files.
Endpoint privacy is conditional on the assumptions in the protocol description.

See the [experiment guide](benchmarks/private-log/README.md) for the
paired runs, fresh proof measurements and the two-chain comparison
of segmented and recursive settlement. The [scale study](benchmarks/private-log/incremental.md)
records the separate costs of scanning, certifying a prefix, restoring
an encrypted checkpoint and issuing a payment.
The [matched wallet study](benchmarks/private-log/matched-wallets.md)
compares lists of 4 and 128 with the log on the same ten payments
among 256 accounts, including both active wallets' updates.

The [online log study](benchmarks/private-log/online.md) compares recursive
payments with Anonymous Zether after 16 settled transfers. It also checks
paired histories with checkpoint reuse and measures synchronized wallets.
The [log session theorem](lean/Perc20/PrivateLogSession.lean) compares
delivery rules under a common renderer. The cryptographic assumptions of
the [online simulation](docs/private-log.md#online-simulation-for-the-recursive-log)
remain separate.

## Conference implementation

The evaluation uses the included Noir circuits and Barretenberg UltraHonk.
These runs do not verify earlier estimates for a Groth16 implementation.

## Current scope

The two original circuits use exponential ElGamal ciphertexts on
Noir's native embedded curve. `encrypted_leq` is the smaller reconstruction
baseline. `tricipher` is the combined relation and proves in one
UltraHonk proof that:

1. two ciphertexts under different public keys encrypt the same private
   64-bit amount, using independent canonical non-zero randomness;
2. the prover knows the canonical non-zero secret key for the first public
   key;
3. a public bound ciphertext under that key decrypts to a private 64-bit
   bound, and `amount <= bound`; and
4. the proof's public statement contains a domain-separated operation context:
   chain ID, contract address, operation type, sender, counterparty, and nonce.

The accepted operation tags are `transfer`, `approve`, and `transferFrom`.
They reuse the same cryptographic relation; the caller is responsible for
mapping each operation's account roles and current encrypted state to the
public inputs.

The smaller `encrypted_leq` circuit proves that:

1. the prover knows the secret key corresponding to the public ElGamal key;
2. the public amount ciphertext decrypts to a private 64-bit `amount`;
3. the public bound ciphertext decrypts to a private 64-bit `balance`; and
4. `amount <= balance`.

Using `u64` witnesses makes the integer domain explicit and prevents field
wraparound from being interpreted as a valid comparison. Neither circuit
reveals its plaintexts or secret key. Scalar witnesses are range-checked
against the Grumpkin scalar modulus rather than silently reduced modulo it.

Noir's native embedded curve differs from Ethereum BN254 G1. Measurements
of this UltraHonk implementation cannot establish proof sizes or gas costs
for Groth16 or the BN254 precompiles.

## Layout

- `noir/encrypted_leq`: circuit, tests, and a valid proving fixture.
- `noir/tricipher`: combined cross-key equality, encrypted bound, comparison,
  and operation-context circuit.
- `solidity/src/PERC20OperationAdapter.sol`: context/nonce enforcement,
  encrypted balance and allowance transitions, and bounded snapshot history.
- `solidity/fixtures`: valid transfer, approve, and transferFrom proofs.
- `solidity/test`: valid-proof and tamper-rejection tests for the generated verifier.
- `lean`: Lean model and proofs of retention, accounting, and list–ring agreement.
- `benchmarks`: checked-in raw samples and measurement notes.
- `scripts/bootstrap_noir.sh`: installs pinned tools under `.tools`.
- `scripts/bootstrap_foundry.sh`: installs and checksum-verifies pinned Foundry tools.
- `scripts/test_encrypted_leq.sh`: formats, compiles, and tests the circuit.
- `scripts/prove_encrypted_leq.sh`: generates and verifies an UltraHonk proof and Solidity verifier.
- `scripts/test_solidity_verifier.sh`: runs the Solidity integration tests.
- `scripts/benchmark_encrypted_leq.sh`: records timing, size, bytecode, and local-EVM gas data.
- `scripts/test_tricipher.sh`: formats, compiles, and tests the combined circuit.
- `scripts/prove_tricipher.sh`: generates and verifies the combined UltraHonk proof and verifier.
- `scripts/test_tricipher_verifier.sh`: runs combined-proof Solidity integration tests.
- `scripts/benchmark_tricipher.sh`: measures the combined proof locally or on the benchmark host.
- `scripts/generate_operation_fixtures.sh`: generates all three operation proof fixtures.
- `scripts/test_operations.sh`: tests the operation layer with generated UltraHonk proofs.
- `scripts/benchmark_operations.sh`: sends real operation transactions to local Anvil and records gas.
- `scripts/benchmark_window.sh`: repeats a 32-credit trace across five history capacities and records gas, storage, and proof survival.
- `scripts/benchmark_inbox.py`: compares the bounded history with a holder-merged inbox using the shared verifier and matched credit schedules.

## Quick start

```bash
./scripts/bootstrap_noir.sh
./scripts/bootstrap_foundry.sh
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
PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_inbox.py solidity/out/inbox-benchmark
(cd lean && lake build)
```

The pinned versions are documented in `TOOLCHAIN.md`.

## Scope boundary

The operation adapter now compares every context field, atomically consumes a
per-caller nonce, performs encrypted balance/allowance transitions, and keeps
a fixed-capacity circular balance history or an unbounded comparison history. It follows the paper's two-party
`transferFrom` semantics, where the allowance receiver is also the recipient.

This remains a reference operation layer rather than a complete token:
the open deployment tasks include supply proofs, registration DLP proofs,
and third-party `to` support.
See `solidity/README.md` for the exact boundary.

## Private recipient experiment

Run the real-proof fixture and EVM checks from the implementation root.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_recipient.py

The Solidity README describes the candidate set, public metadata, privacy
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
Omit --all from both commands for the four-member experiment alone.
The second reuses those proofs on an isolated Anvil node. Omit --reuse to
regenerate them. See [settlement and assumptions](solidity/README.md),
[the formal model](lean/README.md) and [the receipt schedules](benchmarks/private-transfer/README.md).
This is a transfer-only research prototype with public test keys and
deterministic fixtures. It provides no production wallet, anonymous network transport,
fee mechanism, general token bridge or production security assurance.

## Overlapping sets in one registry

Each payment can select a different ordered subset. A single account has
one encrypted balance and one encrypted outgoing version in the registry.
The same tag prevents a second debit across sets, even if local positions
or verifier widths differ. Public sets and equal tags can reveal the payer
when competing packets share only one possible account.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_overlap.py solidity/out/overlap.csv

The [overlap benchmark](benchmarks/overlap/README.md) tests widths
4 through 128. It checks all 88 outcomes against reconstructed roots
and measures the initialization cost of preallocating counter storage.
See [contract details](solidity/README.md) and [Lean scope](lean/README.md).

## Comparison with Anonymous Zether

The [matched transfer benchmark](benchmarks/anonymous-zether/README.md)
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

The [set disclosure experiment](benchmarks/set-privacy/README.md)
checks all 105 alternative list and recipient choices in an eight-account
example against the EVM. It gives separate exact calculations for
unchanged retries, changing only the covers, independently choosing
the recipient and unequal payment activity. All accounts are synthetic.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_set_privacy.py
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_set_privacy.py solidity/out/sets

## Keeping the same list while a payment is pending

The [local wallet outbox](scripts/private_wallet.py) records a packet before
it goes to a relay. It refuses a different list for the same outgoing
version. A pending user can stop retries or explicitly compete on the same
list. A separate verifier accepts a cancellation that advances the version
without moving funds. Any earlier packet may win until settlement.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_wallet.py
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_wallet.py solidity/out/sets/wallet.csv

The [reproduction notes](benchmarks/set-privacy/README.md) document the
six delivery orders, trust assumptions, recipient restrictions and exact
scope of the single-guess calculation. This experiment uses a new registry.

## Conditional relay simulation

The [simulation argument](docs/relay-simulation.md) specifies the private
interface, passive disclosures, one shared verifier family and each term
in the distinguishing bound. The [six-verifier experiment](benchmarks/relay/README.md)
checks 288 deliveries in one registry. To reuse the complete overlap fixtures:

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_relay.py
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_relay.py solidity/out/relay --reuse

Omit --reuse to regenerate all six widths. The concrete tag assumption
and joint proof simulation are open. The local runs check execution.

## Spending an incoming credit

The [recipient experiment](benchmarks/receipt/README.md) uses full-width
random secrets and fresh coins. An initially empty wallet starts a new
process after the first receipt. It checks its notification against the
settled changes and both live ciphertexts, then proves a new payment.
The contract and the payment circuit are unchanged. See the
[notification assumptions](docs/relay-simulation.md#visible-notices)
and the [Lean model](lean/README.md#recipient-openings).

    python3 -m venv .tools/receipt
    .tools/receipt/bin/python -m pip install -r scripts/requirements-receipt.txt
    .tools/receipt/bin/python scripts/test_receipt.py
    .tools/receipt/bin/python scripts/benchmark_receipt.py solidity/out/receipt.csv

## Issuance, cancellation and passive disclosures

With the same receipt environment, run the [mixed session](benchmarks/relay/README.md#payments-and-cancellation-with-notices)
and the [two-packet calculation](benchmarks/set-privacy/README.md#known-receive-only-keys).

    .tools/receipt/bin/python scripts/benchmark_session.py solidity/out/session
    python3 scripts/test_passive_privacy.py
    python3 scripts/passive_privacy.py solidity/out/passive.csv

The first experiment compares the private ledger, public label replay
and EVM decisions across 48 schedules. The calculation separately
predicts optimal single guesses for both roles when the observer has
designated receive-only keys. The [Lean session proofs](lean/README.md#adaptive-wallet-sessions)
cover abstract histories and count the encryption challenges.
