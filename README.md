# PERC-20

A wallet can prove that it has enough tokens for a payment, then spend
those tokens before the contract verifies the proof. Incoming transfers
also change the balance, but they leave the original payment fully funded.
PERC-20 lets a smart contract reject a second use of the same funds
without revealing the amount or either account address.

This repository accompanies *PERC-20: Privacy-Preserving ERC-20 Protocol
with UC Analysis and Lean Verification*. It includes the reference
implementation, Lean proofs, experiment scripts and recorded measurements.

## Check a result

From the repository root, run the following commands with Python 3.11 or
later. They use the standard library and the archived CSV files. No network
access, prover or blockchain node is required.

```bash
python3 scripts/report_online.py
python3 scripts/test_online.py
```

The first command reconstructs [Table 4](benchmarks/private-log/online.md#table-4).
In a local test with 16 accounts and 16 prior transfers, the first
payment used a median of 1,037,398 gas with the PERC-20 log and 7,274,736
with Anonymous Zether. Preparing that payment took longer with the log
(7.73 s versus 0.82 s). Both wallets started from synchronized inputs.

The second command tests the recorded traces. The
[reproduction guide](REPRODUCE.md) maps each table to its evidence
and lists the other reports.

## Explore the implementation

| Component | What to inspect |
| --- | --- |
| [Recursive log](docs/private-log.md) | A wallet reconstructs its balance locally. A single-use tag lets the contract reject a second debit while allowing incoming credits. |
| [Wallet updates](benchmarks/private-log/incremental.md) | Wallets reuse saved work or [defer proof generation](benchmarks/private-log/deferred/README.md) until the next payment. |
| [Public candidate lists](benchmarks/set-privacy/README.md) | The experiments measure what public lists and repeated payment attempts reveal about the participants. |
| [Operation adapter](solidity/README.md) | The adapter supports transfers and allowances with public addresses and encrypted balances. |
| [Noir circuits](noir/) and [Solidity contracts](solidity/src/) | The circuits define proof statements. The contracts verify proofs and update the ledger. |
| [Local experiments](docs/experiments.md) | Run new trials with the [pinned toolchain](TOOLCHAIN.md) and compare them with the [archived measurements](benchmarks/). |

## Check the Lean proofs

With Lean and Lake installed, use the [pinned Lean version](lean/lean-toolchain).

```bash
(cd lean && lake build)
```

The [Lean guide](lean/README.md) describes the formal models and their
assumptions. The proofs cover ledger properties such as agreement on
settlement decisions when wallets defer proof generation. The
[relay simulation](docs/relay-simulation.md) and the
[recursive log privacy argument](docs/private-log.md#online-simulation-for-the-recursive-log)
are separate analyses. The Lean proofs do not certify the deployed bytecode.

## Scope and test data

The log and candidate-list ledgers support transfers only. The public-address
adapter uses a two-party form of `transferFrom` in which the caller receives
the funds. The experiments use synthetic accounts and local chains. Treat
all bundled keys and witnesses as public test data. Never use them with
real funds.
