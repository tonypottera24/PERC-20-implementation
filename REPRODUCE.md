# Reproducing the PERC-20 results

Run the commands from the repository root. If you are using the
supplementary archive, extract `PERC-20-artifact.zip` and work inside
`artifact/`. Both layouts use the same relative paths. The included
keys and witnesses are public test fixtures for local runs only.

## Read the results without running a prover

Use Python 3.11 or later. The following reports use the standard
library and the archived CSV files. Each report checks the inputs
before printing the measurements. No network connection is needed.

    python3 scripts/report_online.py
    python3 scripts/report_matched_wallets.py
    python3 scripts/report_deferred.py
    python3 scripts/report_lag.py
    python3 scripts/report_supplement.py

The five reports cover Tables 4, 9, 10 and S1–S4. For Tables 5–8 and 11,
follow the table-specific guides below. In the [CSV files](benchmarks/),
`_ms` and `_s` denote milliseconds and seconds, `_bytes` denotes bytes,
and gas columns report gas units.

Times include different stages of the payment pipeline. For example,
Table 4 begins with synchronized wallets. Table 10 includes the earlier
wallet work in Prior. Its 1,024-event rows describe one local observation
per policy and exclude settlement. Read each experiment's guide before
comparing timings.

## Main manuscript

| Table | Evidence |
| --- | --- |
| 1 | Section 2 derives costs from the cited protocols. See the [log specification](docs/private-log.md) for the PERC-20 log. |
| 2 | The [public-endpoint adapter](solidity/src/PERC20OperationAdapter.sol) and its operation tests implement the transition rules. |
| 3 | The [Lean guide](lean/README.md) describes the formal statements and assumptions. |
| 4 | [Recursive log and Anonymous Zether](benchmarks/private-log/online.md) uses az-log.csv after a shared history of 16 transfers. |
| 5 | [Overlapping public lists](benchmarks/anonymous-zether/README.md) uses overlap.csv with the P and AZ rows and five trials per width. |
| 6 | [Single-segment calls](benchmarks/private-log/README.md) uses profiles.csv and medians of nine calls per setting. |
| 7 | [Segmented and recursive settlement](benchmarks/private-log/README.md) uses recursive.csv at heights 4, 5, 9 and 13. |
| 8 | [Incremental wallets](benchmarks/private-log/incremental.md) uses scale-8.csv, scale-256.csv and scale-1024.csv. |
| 9 | [Paired wallet costs](benchmarks/private-log/matched-wallets.md) uses matched-wallets.csv with three runs of ten payments per design. |
| 10 | [Sixteen accounts](benchmarks/private-log/deferred/README.md) and [five lag limits](benchmarks/private-log/lag/README.md) have separate workloads. Use both reporting scripts. |
| 11 | [Public candidate lists](benchmarks/set-privacy/README.md) uses policies.csv and passive.csv. The reported probabilities are calculated over the stated sampling model. |

## Supplement

Run [report_supplement.py](scripts/report_supplement.py) for all four
tables. The paths below include instructions for fresh local runs.

| Table | Workload and data |
| --- | --- |
| S1 | [Fixed groups](benchmarks/private-transfer/README.md), receipts.csv |
| S2 | [Overlapping lists](benchmarks/overlap/README.md), receipts.csv |
| S3 | [Recipient preparation](benchmarks/receipt/README.md), trials.csv |
| S4 | [Public-endpoint retention](benchmarks/2026-12-01-macos-m5-window/README.md), the k0, k1, k4, k8 and k16 directories |

## Check the formal statements and repeat the experiments

With Lean and Lake available, build the library using the
[pinned toolchain](lean/lean-toolchain).

    (cd lean && lake build)

Start with [PrivateTransfer](lean/Perc20/PrivateTransfer.lean) and
[PrivateRefinement](lean/Perc20/PrivateRefinement.lean) for the
authorization rule. [PrivateLog](lean/Perc20/PrivateLog.lean) and
[PrivateLogSession](lean/Perc20/PrivateLogSession.lean) cover replay
and delivery. [PrivateLag](lean/Perc20/PrivateLag.lean) proves the
remaining work bound and ledger agreement across schedules. The
statements concern abstract ledgers under the assumptions of Section 5.
The cryptographic simulation in Section 4 is a separate argument.

The [experiment guide](docs/experiments.md) and [tool versions](TOOLCHAIN.md)
describe the Noir, Barretenberg, Solidity, Foundry and wallet dependencies.
Fresh runs may require network access to install dependencies and obtain the
pinned Anonymous Zether baseline. Use separate output directories for new
measurements. Randomness affects proof bytes and gas. Timing also depends
on machine load.
