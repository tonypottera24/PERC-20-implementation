# Limiting replay at the next payment

## Reproduce

Run the report from the implementation root with Python 3.11 or later.
It reads the two CSV files here and uses only the standard library.
For a live local run, follow the [toolchain guide](../../../TOOLCHAIN.md)
and install the [wallet dependencies](../incremental.md) first.

    python3 scripts/report_lag.py
    .tools/receipt/bin/python scripts/test_lag.py
    .tools/receipt/bin/python scripts/benchmark_lag.py solidity/out/lag
    python3 scripts/report_lag.py solidity/out/lag

## What the limit controls

The [wallet API](../../../docs/private-log.md#limiting-replay-before-payment)
can view receipts independently of its proving window. Each policy takes
the same finalized events. At observed height h, a finite limit L advances
the window from a to max(a, h−48L). The saved window includes records
beyond the last certified offset. The limit applies after maintenance
succeeds at h. The wallet can owe more work if observation has advanced
without maintenance. Full deferral, represented by inf in the data and
None in Python, skips background proof construction.

[PrivateLag.lean](../../../lean/Perc20/PrivateLag.lean) proves the
remaining record and proof counts for arbitrary positive stride. At
height 1,024 and stride 48, 20 persistent certificates cover 960
records, leaving 64 in the final proving window. Each policy builds
exactly these 20 certificates across maintenance and return. Two fresh
proofs for payment are additional. Only the final proof is submitted.

## Matched run

One local Cancun Anvil deployment served all five policies. We enrolled
1,024 accounts. A unit cycles from account 0 through successive triples
of other accounts and back, reaching indices 1 through 768 over 1,024
synthetic events. Account 1,023 holds a separate unit and never
participates in the cycle. We seeded the digests and spent tags directly
in the local test fixture. The 1,024 earlier events do not have measured
transaction costs.

Each policy uses a fresh wallet with the same enrollment, observed
events and prover programs. No wallet reuses another policy's proofs.
The order was 2, 0, inf, 4, 1. We supplied 21 batches of 48 events
followed by 16, one batch at a time, and ran maintenance after each.
The wallet checked the displayed cursor, retained height and proof
count throughout. [batches.csv](batches.csv) records each observation
and maintenance interval. Background work ran serially between batches.
Even L = 0 follows the same two passes over events as the other limits.
The no-op scheduler call is timed when there is nothing to advance.

After an encrypted save and restart each wallet pays its unit to
account 0 at height 1,024. The EVM accepts each call in isolation,
returning to the same state before the next policy. The harness checks
the shared tag, recipient opening and payer balance and version after
each settlement. [payments.csv](payments.csv) records the return times
and actual EVM receipts. Each row is one observation per policy. Other local processes,
including short builds, could affect the timings. The experiment measures
how work is split and the scale of local delays. It cannot rank close
timings or characterize other hardware and networks.

## Time accounting

- View is the sum of the initial reads and updates of the displayed
  account. Maintenance includes local rereads, advancing the proving
  window and checking any prefix proofs. Prior is their sum.
- Replay measures the remaining local reads and missing prefix proofs
  after reopening the cache. Gap and Due count those events and proofs.
- Ready includes Replay plus the fresh payment proofs, native checks
  and encoding. Total is Prior plus Ready, computed before rounding.
  Timers exclude setup, save and restore, network, submission and
  settlement. Public reads are local in this benchmark.
- The 16-account comparison in [the first panel](../deferred/README.md)
  uses three return trials per policy. Its separate one-wallet long run
  uses different keys and a single observation batch. The timing rows
  below come entirely from the matched five-policy experiment.

| L | View (s) | Maintenance (s) | Prior (s) | Built | Gap | Due | Replay (s) | Ready (s) | Total (s) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 0 | 4.26 | 165.68 | 169.94 | 20 | 0 | 0 | 0.00 | 17.09 | 187.03 |
| 1 | 4.27 | 153.72 | 158.00 | 19 | 48 | 1 | 7.89 | 23.41 | 181.41 |
| 2 | 4.68 | 165.77 | 170.45 | 18 | 96 | 2 | 17.07 | 33.04 | 203.49 |
| 4 | 4.20 | 123.91 | 128.12 | 16 | 192 | 4 | 31.89 | 47.68 | 175.79 |
| inf | 4.31 | 0.00 | 4.31 | 0 | 1,024 | 20 | 168.61 | 184.83 | 189.14 |

The limit bounds outstanding work at a completed update. It gives no
deadline. Packet preparation and replay must be private under the relay
model. An observer of ledger retrieval timing or range can learn when a
wallet needs to catch up.
