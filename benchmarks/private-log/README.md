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
