# Reproducing the incremental wallet measurements

Use the pinned [toolchain](../../TOOLCHAIN.md) and Python 3.11 or newer.
Run from the implementation root. The full study is CPU and memory
intensive. Run the two benchmarks in sequence. Their generated verifier
sources use the same temporary output paths. No public network is used
for settlement.

    export PYTHONDONTWRITEBYTECODE=1
    python3 -m venv .tools/receipt
    .tools/receipt/bin/python -m pip install -r scripts/requirements-receipt.txt
    .tools/receipt/bin/python scripts/test_incremental_log.py
    .tools/receipt/bin/python scripts/benchmark_incremental_log.py solidity/out/stream
    .tools/receipt/bin/python scripts/benchmark_wallet_boundaries.py solidity/out/stream

For one profile use --accounts 8, 256 or 1024 on the scale command.
--max-height 64 runs only the first two measurements. The last command
accepts --only rollover or --only live. The offline tests use a toy
operation to count event reads and a stub certificate to check window
arithmetic. All published measurements use the pinned Grumpkin routines
and real UltraHonk proofs. The log_batch helper amortizes command startup
over at most 32 operations. A singleton uses its own one-point helper.
Larger partial batches pad with copies of the last operation. Padding
does not read additional events.

## Table 11 and scale-*.csv

Each directory uses independent test keys, a fresh pair of deployed EVM
verifiers, stride 48 and one local Cancun chain. Supply is one unit.
Starting with wallet zero, send it through three other members and back.
Successive cycles use successive triples of nonzero indices, wrapping
around the directory. This exercises large directories without asserting
that every member is active or that the schedule is anonymous. Construct
the encrypted fields from fresh ephemeral scalars, the actual directory
and an independent plaintext model of balances and versions.

For each measured height the harness seeds the fresh local test state
with the synthetic height, complete digest history and spent tags using
the compiler's storage layout. Earlier events are synthetic, without an
individual settlement proof per event. The wallet gets the events and
its own keys. It certifies every discarded block with actual proofs. A
payment of one unit from account zero to the last member then goes
through the deployed verifier. Check the resulting receipt, head, tag,
recipient opening and payer state, then revert the measured call so the
same fixture can continue to the next height. Final states of the
scanning wallet are compared with both a separate full scan and the
expected balance and version (1, h/4). The CSV contains one payment per
directory and height. Randomized proof bytes, gas and timing will vary.

| Column | Meaning |
|---|---|
| accounts, history, stride | Directory size, reference height h and width w |
| blocks, resumed, retained | Number of certified blocks, records certified, records retained |
| full_scan_ms | Separate decode and fold of all h events, without prefix proving |
| one_event_ms, delta_blocks | Processing the last event from h−1 and number of certificates built in that update |
| restore_ms | Reading and decrypting the saved file at h−1 and reconstructing retained cursors in a newly initialized wallet |
| cumulative_sync_ms | Sum of actual sync calls from genesis, including all witness, proof and native verification work for discarded blocks |
| cumulative_witness_ms, cumulative_prove_ms | Witness and proof components of that cumulative cost |
| payment_witness_ms, payment_prove_ms | Witness and proving subprocess times for a new payment after synchronization, summed across its one or two circuits |
| payment_wall_ms | Local preparation and proving, including native checks on the recursive route. Excludes EVM settlement |
| window_bytes | Approximate reachable Python heap of the retained Window including shared objects counted once |
| sealed_bytes | Actual encrypted file size at h, excluding key, directory, software, prover workspace and saved head kept externally |
| child_peak_kib | High-water resident size of a terminated child process up to this row in the fresh directory run, including tools and compilation |
| reference, accepted, head | Payment reference, success and resulting height before rollback |
| proof_bytes, call_bytes, gas | Submitted proof length, full calldata length and receipt gas including calldata |

Sync excludes enrollment, setup, generation and transport of events,
saving, restoration, comparison scans and test payments. It is a single
forward pass with stops at each h−1 and h. Its cumulative time measures
the work to reach h with this batching schedule. It is not a second,
independently timed cold run per row. The full scan is a decoding-only
baseline. No extrapolation from a single profile is used. The memory
column for child processes is a running maximum, not a sum of all process
memory. The wallet window excludes the public directory and the fixture
generator. The active ledger retains two new storage entries per payment.

## rollover.csv

For eight accounts at width 48, repeat three times on one synthetic
history. Time each event at heights 96, 97, 98, 144, 145 and 146 after
catching up to its predecessor. The first two checkpoint creations occur
at 97 (base) and 145 (step). The four other positions need only a wallet
update. These times include native proof verification and omit saving
and restoring. Compare every cursor with full replay. This experiment
does not submit new payments.

## live.csv

A separate eight-member deployment at width four starts with an empty log
and one token held by wallet zero. Wallets zero and one alternate sending
the entire token. Before each payment the sender opens its encrypted file
and processes any missing receipt. It also processes its own debit before
saving. Each of the 16 accepted records comes from a verified EVM
transaction. The harness checks two rejected retries separately after
calls referencing heights 4 and 13. Only successful calls appear in the
file. Final scans of both wallets must agree with balances (1, 0) and
outgoing versions (8, 8). This trace checks the end-to-end path at short
depth. It does not time 1,024 consecutive settlements.
