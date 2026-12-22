# Recursive payments after a shared history

## Reproduction

Use the [pinned toolchain](../../TOOLCHAIN.md) from the implementation
root. The report and tests need only Python 3.11 or later.

    python3 scripts/report_online.py
    python3 scripts/test_online.py

The local benchmarks use PyNaCl, Noir, Barretenberg and Foundry. The
comparison also needs Node.js, npm and Git. Install the receipt packages
as in [the incremental wallet guide](incremental.md). Run the two
experiments in sequence. The first fetches the [pinned Anonymous Zether
revision](https://github.com/Consensys-inc-archive/anonymous-zether/tree/be12ba6336607b26f235730a0c792a00d79625b5)
and uses the npm lock file with lifecycle scripts disabled. The archived
run used a local checkout at that commit and cached dependencies with
the same lock file. Output files contain synthetic account indices and
measurements. Randomized proofs, receipt gas and timings vary.

    export PYTHONDONTWRITEBYTECODE=1
    .tools/receipt/bin/python scripts/benchmark_online.py solidity/out/online
    .tools/receipt/bin/python scripts/benchmark_population.py solidity/out/online/population.csv
    python3 scripts/report_online.py solidity/out/online

## Table 5

The [measured pairs](az-log.csv) use two local Cancun Anvil chains with
chain ID 31337. Each has 16 enrolled accounts. Accounts 0 and 1 hold
100 units each and all others hold five. Accounts 3 and 4 pass one unit
back and forth 16 times. All history payments pass through deployed EVM
verifiers. The log uses stride four. The AZ harness uses a 3,600-second
test epoch and advances the local clock by one epoch after each history
payment. The [AZ history](az-history.csv) contains the 16 receipt costs.
After this prefix the balances equal their initial values. There is no
epoch change between the next two submissions.

Both payers prepare against the common state before either submits.
Account 0 pays 2 an amount of 40, then account 1 pays 2 another 40.
AZ lists the entire directory in opposite-parity role order. The log
has no public list. Both log payers start with a saved proof through
record 8, produce the next inner proof and finish with one recursive
proof. Both submit against height 16. The harness checks all balances
through log replay or AZ's encrypted account reads. The recipient has
85 after the second log settlement. AZ reports five in the current
epoch and 85 when queried for the next epoch.

After one warm-up per system, five trials alternate which system runs
first. Restore the two ledgers to the same prior history between trials.
The sender cursors at height 16 remain unchanged. Report the median
for each payer and system separately. Each gas reduction is computed
from the two corresponding medians.

| Payer | System | Receipt gas | Proof bytes | Call bytes | Ready (s) |
|---|---|---:|---:|---:|---:|
| A | AZ | 7,274,736 | 3,776 | 6,212 | 0.82 |
| A | Log | 1,037,398 | 10,304 | 10,788 | 7.73 |
| B | AZ | 6,977,689 | 3,776 | 6,212 | 0.82 |
| B | Log | 1,039,338 | 10,304 | 10,788 | 7.68 |

Ready runs from synchronized local inputs through encoding the call.
The log includes path preparation, fresh prover processes, witness and
proof I/O and native recursive checks. AZ runs the upstream prover in a
warm JavaScript process. The benchmark orders keys directly, omitting
a production wallet shuffle. State retrieval, synchronization, settlement,
transport, epoch waiting and setup are outside Ready. Gas includes
calldata. AZ uses Solidity 0.7.0 targeting Istanbul. The log uses Solidity
0.8.27 targeting Cancun. Both use 200 optimizer runs. The proof systems,
amount widths, enrollment and disclosure models differ. The comparison
prices these implementations on this schedule and cannot isolate one
primitive or establish equivalent privacy.

## Paired disclosures with reuse

The [paired rows](paired-recursive.csv) follow the same 16-payment log
prefix. Each branch issues three packets at height 16. The first payment
is from 0 to 2 for 30 in one branch and from 1 to 6 for 50 in the other.
Its competitor cancels to exposed dummy 14. Both drafts use the very
same saved certificate object in that branch, with independent issuance
randomness. A credit of 10 from the other funded account arrives first.
The original payment succeeds, cancellation and retry fail. The payee
then forwards 20 to 5 or 7 at height 18. The first payer pays exposed
account 15 two units at height 19. The latter two offers use checkpoints
through height 12. Every offer uses the recursive route.

The driver checks all 16 balances and versions in each branch. Labels
are assigned in issue order. Passive wallets 14 and 15 inspect each
packet, including rejected ones. The comparison covers reference heights,
handles, equality names, passive notices, decisions, resulting heights
and proof and call lengths. The saved height is private instrumentation.
Gas is public and varies. The test makes no statistical claim about gas,
proof bytes or privacy. See the [conditional simulation](../../docs/private-log.md#online-simulation-for-the-recursive-log).

## Wallet work

[cohort.csv](cohort.csv) records the 16 updates for each of 16 wallets
during the common log prefix, one serial run. Each wallet receives one
event at a time. Each row checks the balance, version and saved height.
Only the payer row records packet preparation and receipt gas. The sync
timer covers local opening, replay and all checkpoint work, including
native verification. It excludes reading the receipt, transport, storage,
payment preparation and mining. All wallets certify a base at event 9
and a step at event 13. Summing 256 updates gives 103.76 seconds, with
90.72 seconds on the 14 nonparticipating wallets. These are summed
wallet times. Parallel users need not experience this delay.

[population.csv](population.csv) measures 1,024 individual wallets
scanning the same 32 synthetic events from height 1,024 through 1,056.
The fixture supplies the starting cursor of each wallet from an independent
plaintext model of the four-hop cycle. Each wallet does its own batched
key agreement, opening and fold. Compare every final balance, version,
digest and received sum with the control. At width 48 no checkpoint falls
in this interval. The 32,768 event checks took 100.68 seconds in total,
with a median of 97.55 ms per wallet. This test excludes proof generation, setup, downloads,
and EVM calls. It does not measure replaying 1,024 events on every wallet.

For a wallet that maintains its checkpoint from genesis, the exact number
of prefix constructions after h positive events is max(0, floor((h−1)/w)−1).
With 1,024 synchronized wallets at h = 1,024 and w = 48 the resulting
count is 20,480. This is a derived count. Table 11 separately times one
wallet reaching that height. See [scale-1024.csv](scale-1024.csv), where
the cumulative proving column is 147.11 s of 158.65 s total synchronization.
