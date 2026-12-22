# Viewing now and proving later

A wallet can follow its balance while leaving its proving window at an
older height. See the [policy and API](../../../docs/private-log.md#deferred-prefix-generation)
and [Lean proof](../../../lean/Perc20/PrivateDeferred.lean).
This study uses the same recursive verifier and payment format for every
policy. Delaying maintenance saves proof work only through the end of
the observation period or for a wallet that never catches up.

## Reproduction

From the implementation root, the report reads the archived CSV files
with Python 3.11 or later and the standard library. The tests use the
PyNaCl environment from [the synchronization guide](../incremental.md).
For live local experiments install the [pinned tools](../../../TOOLCHAIN.md).
Run the two benchmarks in sequence in separate processes. Generated
proof bytes, gas and timings vary.

    python3 scripts/report_deferred.py
    .tools/receipt/bin/python scripts/test_deferred.py
    .tools/receipt/bin/python scripts/benchmark_deferred.py solidity/out/deferred
    .tools/receipt/bin/python scripts/benchmark_deferred_scale.py solidity/out/deferred
    python3 scripts/report_deferred.py solidity/out/deferred

## Sixteen settled payments

[cohort.csv](cohort.csv) follows all 16 accounts through a fresh run
of the [shared history](../online.md). Accounts 0 and 1 start with 100,
the others with five. Accounts 3 and 4 alternate sending one unit to
each other for 16 settlements on local Anvil, with stride four. Each
eager wallet processes one authenticated event at a time. Persistent
certificates occur on events 9 and 13. Temporary proofs generated when
paying do not enter that count. Timed updates include local viewing,
replay, witness generation, prefix proving and native verification.
The active sender's ready time and receipt gas are separate columns.

[views.csv](views.csv) replays those same finalized events individually
for each of the 14 nonparticipants, with the same keys. An additional
copy of account 0 performs one background refresh through event 12.
All views are checked against the expected balances, versions and
finalized prefix at each step. The comparison uses the same active-wallet
times on both sides and substitutes the 14 viewing times for their eager
updates. It excludes the extra background control. This is a sum of local
wallet times in one run, outside the preparation of the 16 transfers,
transport, mining, fetching receipts and durable storage. We measured
eager updates during settlement and viewing after that history was
complete. They used the same event order and batch size, without
interleaving or concurrent background jobs.

The active pair spent 12.87 s on updates. The 14 other wallets spent
90.97 s on eager maintenance or 18.75 s viewing. This gives 103.84 s
versus 31.62 s for all 16 wallets, a 69.55 percent reduction through
height 16. The 14 viewing wallets deferred two certificates each, leaving
four constructed instead of 32. If m of these wallets catch up to that
same height, the count becomes 4 + 2m. All 32 are needed when m = 14.
These counts exclude temporary payment proofs and retries.

## First payment after inactivity

[return.csv](return.csv) restores the same payer, account 0, in each of
three states. Eager maintenance is current at 16 with a certificate
through eight. The background policy starts payment from a window
updated at 12 with a certificate through four. Full deferral starts at genesis with only the
view current. The background refresh is scheduled between events and its
time is counted before payment. The policy is explicit and runs serially.
It does not assume overlap with viewing.

The payer offers 40 to account 5 against height 16. Each policy runs
three times in rotating order, once in each position. Restore the initial
cache and ledger before each measurement. Check that all nine packets
have the same authorization tag and that each settles in isolation.
The earlier maintenance cost is a single sum for account 0. Replay covers
the stream of locally available events, checking the view and constructing
missing certificates. Ready includes Replay, fresh witness and proof work,
native checks and call encoding, excluding restart, network reads, relay
and settlement. Medians are per column. Adding Prior to Ready estimates
the measured local work through one return. Totals use unrounded values.

| Policy | Prior (s) | Events replayed | Replay (s) | Ready (s) | Prior + Ready (s) |
|---|---:|---:|---:|---:|---:|
| Eager | 6.58 | 0 | 0.00 | 7.55 | 14.12 |
| Background | 2.64 | 4 | 3.82 | 11.35 | 13.99 |
| Deferred | 1.34 | 16 | 5.15 | 12.76 | 14.11 |

[forward.csv](forward.csv) keeps a deferred payment on the restored
chain. A separately prepared eager payment at the same outgoing version
and a byte-for-byte retry both fail. Account 5 observes the credit,
restarts with its proving window at genesis and spends its full 45 units
to account 6 at height 17. The harness checks the new payer cursor and
replays all 18 settled events for all 16 accounts to check balances and
versions. Only the forward row times a new payment in this file.

## Longer inactivity

For the matched five-policy experiment in the second panel of Table 10
see [the lag study](../lag/README.md). The following standalone check
uses its own account keys and a single observation of the entire range.


[long.csv](long.csv) uses a separate synthetic history of 1,024 events
among 1,024 accounts, stride 48. One unit returns to zero after each group of three
intermediate recipients, advancing through accounts 1 to 768 as in the
scale study. A second unit belongs to the last account,
which the cycle never visits. We seed local Anvil with the public
digests and spent tags. Only the returning wallet's final transfer goes
through the EVM verifier. The wallet observes the full range, saves its
view, restarts, replays from genesis, proves and sends one unit to
account 0. Check its new balance and version and the recipient opening.
This is one payer and one run, not an aggregate timing for 1,024 wallets.

Viewing from genesis took 4.16 s without constructing checkpoints.
Payment preparation took 178.18 s after reopening the cache. That
interval included 162.29 s to reread the events and construct 20
persistent proofs. The remaining 15.88 s covered payment
preparation and call encoding. The view is timed separately.

All replay uses local authenticated data. An unavailable event can
prevent payment. A remote server observing the range or timing of a read
can learn when a wallet prepares to spend. The simulation assumes private
reads and an externally given public schedule.
