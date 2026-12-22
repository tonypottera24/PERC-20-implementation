# Payments without a public candidate list

Run from the implementation root with the pinned [toolchain](../../TOOLCHAIN.md).
The offline checks use only the Python standard library and repository modules.

    export PYTHONDONTWRITEBYTECODE=1
    python3 scripts/test_private_log.py
    python3 scripts/benchmark_private_log.py solidity/out/log-results --quick --trials 1
    python3 scripts/benchmark_private_log.py solidity/out/log-results

The full command measures all four configurations. Each uses a fresh directory,
generated EVM-target UltraHonk verifier, separate local Cancun chain and
fixed local contract address. A single relay submits every payment. The
benchmark controls synthetic enrollment and expected states. To generate an
individual proof the wallet takes its own secrets, the public directory and
the accepted on-chain event stream. It receives no other wallet's secrets or
private opening. The local helper runs the pinned Noir Grumpkin library.
Generated proof inputs are temporary. Keep experiments isolated from real funds.

## schedules.csv

Accounts 1 and 4 start at zero. Each other account starts at 100. At stride
four in an eight-member directory, prepare the following four calls at genesis.

| Packet | Sender | Recipient | Amount |
|---|---:|---:|---:|
| pay | 0 | 1 | 30 |
| change | 0 | 3 | 100 |
| cancel | 0 | 4 | 0 |
| credit | 2 | 0 | 10 |

For each of 24 orders, restore genesis and submit the four packets followed
by the first packet again. Exactly one outgoing version of account 0 and the
incoming credit settle. Replaying all eight wallets over each of the six
distinct ordered outcomes checks balances and versions. This part reuses
four proofs. Repeated preparation times describe the original calls.

The full schedule uses ten successful calls, one competing debit and one
retry. Prepare 1 to 3 for 20 solely from the first receipt, then deliver
it after the independent credit. Next submit 0 to 2 for 80, 1 to 4 for
10, 4 to 3 for 3, 3 to 1 for 5, 1 to 0 for 5, 0 to 7 for 5 and 7 to 4
for 105. The last spends the newly credited amount across a third proof
segment. All wallets must agree with the reconstructed balances
[0, 0, 170, 118, 112, 100, 100, 0] and versions [3, 3, 1, 1, 1, 0, 0, 1].
Separate witness checks require the correct credit opening, authenticated
reference and recipient path, sufficient funds and a matching carried balance.

## paired.csv

Use the same eight-member directory for both runs. The first pays 0 to 1
for 30, and the second pays 2 to 4 for 50. Both have a competing request
at genesis, a second payer, one retry, a forwarded payment and a final
two-unit payment to passive account 5. The other passive account is 6.
Each passive wallet independently checks every observed notice, even on
a failed delivery. The two runs match on the explicitly compared ledger
metadata and observed decisions. Their gas costs vary. The CSV labels
are assigned by first occurrence of the actual public tags. This is a
functional check of the declared disclosures, with no statistical privacy
inference. See the [conditional argument](../../docs/private-log.md).

## profiles.csv

At each directory size and stride, three trials begin at genesis. Account 0
pays account 1 30, account 1 pays account 2 20, and account 2 pays account 0
110. The final balances must be 180, 10 and 10. All nine calls per row of
Table 9 require a single segment. The measurements include every trial.
The gates column is the circuit_size reported by bb gates for the EVM
target. The scan includes wallet preparation and local process startup for
each record. Witness and proving times include startup and local file I/O.
They exclude directory initialization, wallet scanning, compilation, key
generation and EVM execution. Receipt gas includes calldata. All values
are for the local deployment. Random proof bytes, gas and timing vary.

## recursive.csv and recursive-circuits.csv

    python3 scripts/test_recursive_log.py
    python3 scripts/benchmark_recursive_log.py solidity/out/recursive-results

The second command builds all circuits and deploys real verifiers on two
temporary Cancun chains with matching domains and the same eight accounts
at stride four. The local setup copies the adapters to the test address.
A draft uses the same event data on both chains. Each successful call
must emit the expected six words and append the identical digest to the
live head. The harness checks the full record lists after every delivery
and every wallet's final balance and outgoing version. The Solidity
deployments and their keys are specific to the experiments.

The first five payments are 0 to 1 for 30, 1 to 2 for 20, 2 to 0 for 10,
3 to 0 for 10 and 0 to 1 for one. Hold a one-unit payment from 0 to 1 at
height 5 and prepare a competing cancellation. First deliver 3 to 0 for
five, then the held payment. Both settle. The cancellation and retry
fail. Account 0 then pays 1 one unit at each height from 7 through 14.
Account 1 spends its full 20 to account 7 at height 15. The final balances
are [85, 0, 110, 85, 0, 100, 100, 120]. The outgoing versions are
[11, 2, 1, 2, 0, 0, 0, 1].

The cold probe at height 13 is rolled back on both chains. Retain the
wallet cache and repeat with fresh randomness at the same reference.
Only the warm call advances the persistent trace at that height. The
four table rows use short4, credit, next9 and cold. No row is a median.
The depth-three and depth-four cold calls deliberately bypass the cache.
The warm call reuses two full blocks and reproves the third and final
blocks. A hit never reuses the direct predecessor of the outer proof.

The seg and single columns refer to the segmented and one-proof adapters.
Receipt gas includes calldata. The single proof for short references is
the very same proof as in the segmented call. The timing columns follow
profiles.csv. For the new path the prefix and final columns separate inner
work from the last proof, and native verification is excluded. The scan
is shared across both trials. A retry reports its original timings.
Reused counts complete prefix blocks, including those nested in a single
cached proof. Circuit sizes are the backend's circuit_size by target.
The measurements cover functional agreement. They give no cryptographic
security estimate or throughput guarantee.

## Incremental recovery and scale

See the [incremental measurement guide](incremental.md) for the three
directory sizes, storage and timing definitions, one-event checkpoint
boundaries and the separate trace with a verified payment at every height.

## Matched list and log payments

The [matched wallet experiment](matched-wallets.md) compares two list
widths and the recursive log on the same ten payments. It reports receipt
gas and separate times for payer preparation, local reads and both wallets'
updates, including the first checkpoint in each wallet.

## Online sessions

The [online study](online.md) covers Table 5 and the recursive
disclosures in Section 6.7. It uses 16 actual EVM transfers before the
measured pair, times every enrolled wallet and separates a larger
viewing-only experiment. The paired.csv experiment above is the
single-segment control.

## Deferring prefix proofs

The [deferred wallet study](deferred/README.md) uses the same events for
eager maintenance and viewing by inactive wallets. It reports the first
payment with and without a background refresh, a spend after receiving
a credit and a separate 1,024-event run. Recompute the table with
`python3 scripts/report_deferred.py` from the implementation root.

The [lag experiment](lag/README.md) uses one shared history and five
independent wallet runs. It separates observing, maintaining certificates,
replaying the gap and generating the first payment. Its results form the
second panel of Table 13.
