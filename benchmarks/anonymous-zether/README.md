# Matched Anonymous Zether and PERC-20 transfers

Table 5 uses the [recursive comparison](../private-log/online.md).
The fixed-group control is in paired.csv. Each row
summarizes two successful local transactions and the first proof timing.
There are 11 measured pairs of implementations per size, or 132 measured
transactions. The earlier 69-receipt experiment in ../private-transfer
tests a different set of schedules and uses a single run per schedule.

## Reproduction

Run from the implementation root after following TOOLCHAIN.md. The reference
machine used Apple M5, Node.js 26.12.1 and npm 11.20.0. Git and access to
GitHub and the npm registry are required to rebuild the baseline. All
accounts and proofs are for local experiments only.

    export PYTHONDONTWRITEBYTECODE=1
    python3 scripts/test_private_transfer.py --all
    python3 scripts/benchmark_zether.py solidity/out/paired.csv
    python3 scripts/benchmark_zether.py --summary benchmarks/anonymous-zether/paired.csv

The last command summarizes the archived run without downloading anything.
For a smoke test add --trials 1 to the second command. The default is 11.
The harness downloads the upstream sources at
[be12ba6](https://github.com/Consensys-inc-archive/anonymous-zether/tree/be12ba6336607b26f235730a0c792a00d79625b5)
in a temporary directory and installs the comparison dependencies there
using npm ci with lifecycle scripts disabled. The Solidity sources and
proof library are unmodified. The driver calls the prover directly with
the required opposite-parity sender and recipient indices. It omits the
wallet's shuffle, network waits and epoch polling. No baseline account
keys or compiled contracts are saved in this repository.

## Workload

For each size, both systems use the same local Cancun Anvil process,
chain 31337, block gas limit 60 million and relay account. PERC-20 uses
Solidity 0.8.27 targeting Cancun. AZ uses solc-js 0.7.0 targeting Istanbul
for its original contract sources. Both use 200 optimizer runs. AZ uses
the upstream ERC-20, burn, transfer and inner-product verifier contracts.
The PERC-20 driver installs the verifier-bound pool runtime at the test
address used by the circuit. Deployment, registration, initialization
and funding are outside the receipts. Protocol fees are zero.

A and B start with 100 each and all others with 5. A and then B each pay
C 40 in separate transactions using the same pre-payment snapshot. There
is no epoch change between these calls. AZ uses a 3,600-second test epoch
to keep the run inside one epoch. Funding occurs in the preceding epoch.
The harness checks the epoch of both transactions. The first AZ receipt
includes rollover, the second does not. The first PERC-20 transaction
populates encrypted counters initially represented by zero words. PERC-20
uses the deterministic synthetic inputs of test_private_transfer.py. AZ
uses fresh test keys and prover randomness. Both generate new proofs per
trial and require successful EVM verification for both transactions.
The driver restores state before each pair of transfers, discards one
warm-up trial per system and size, then alternates which system runs first.

The AZ driver checks expected current and next-epoch balances through
simulateAccounts against known test values. In a separate untimed run it
checks a second A-to-B payment of 55 in isolation, then verifies that the
same call after A pays C fails the nonce check via eth_call. C has a
spendable 5 until rollover, then has 45, sends 25, and the expected next
balances are checked. The corresponding PERC-20 repeat and forward cases
use new proofs at the successor state from the private-transfer suite.

## Fields and interpretation

- first_gas and second_gas are receipt gasUsed including calldata.
- proof_bytes counts the serialized proof argument. calldata_bytes counts
  the entire ABI call including that proof. Both calls must match in size.
- prepare_ms is AZ change and epoch-tag construction or Nargo witness
  execution on a compiled circuit. prove_ms covers the upstream JavaScript
  proof call and serialization or the Barretenberg prove process.
- total_ms is the sum for the first payment before rounding. Report its
  median directly. The AZ timer uses a warm Node process. PERC-20 includes
  CLI startup and file I/O. Neither timer includes compilation, setup,
  retrieving or opening balances, RPC, ABI encoding or verification.

All timing data describe these specific client paths. Different languages,
proof systems, amount ranges (32 versus 64 bits), initial storage writes
and compilers prevent attributing the difference solely to the authorization
mechanism. Ethereum mainnet costs, wallet latency and effective anonymity
are outside the measurement. Proof bytes, epoch number and wall times
vary between runs. The reference CSV preserves the observations used in print.

## Matched payments across overlapping sets

The additional overlap.csv uses the same pinned dependency and unmodified
AZ contracts as the fixed-group experiment. Run from the implementation root.

    export PYTHONDONTWRITEBYTECODE=1
    python3 scripts/benchmark_overlap.py solidity/out/overlap.csv
    python3 scripts/benchmark_overlap_zether.py solidity/out/matched-overlap.csv
    python3 scripts/benchmark_overlap_zether.py --summary benchmarks/anonymous-zether/overlap.csv

After generating the overlap fixtures, add --sizes 4 --trials 1 to the
second command for a smoke test. The full run uses 4, 8, 16, 32, 64
and 128 selected accounts out of twice as many registered accounts.
At each width discard one warm-up and keep five trials per system.
Both packets are proved before either is submitted. Each trial begins at
the same initial state. P and AZ alternate which runs first. Both use
fresh proofs. The plain control replays P's exact packets with the
storage mask disabled, after restoring the chain before initialization.

The driver uses first and pending from ../overlap/README.md. The
candidate sets intersect at B and C for every width. A pays C 40, then
B pays F 10. Both systems get identical membership, initial balances,
amounts, order of delivery and relay. P uses sorted indices and test
coins. AZ uses fresh keys and coins and orders the two roles first to
meet the prover's parity requirement. This fixed role order is for
performance measurement and is excluded from the privacy study.
P checks each root against separately reconstructed encrypted rows.
AZ checks that spendable balances stay unchanged for the current epoch
and that the next epoch reflects both payments. The first transaction
rolls over all selected AZ accounts. The second rolls over the
newly selected accounts within the same epoch.

Both systems run on the same local Cancun node with a 120 million
block gas limit and a 119 million gas limit for each measured transfer.
This permits cost measurement above a 2^24 per-transaction budget.
These settings are for local measurement only. The separate overlap
study runs the preallocated transfers with the smaller transaction limit.

Each of the 90 records reports receipt gas, proof bytes and complete
call bytes for both transactions, including membership paths for P.
The first-payment timers have the same boundaries as the fixed-group
timers. They exclude path assembly and account lookup. Plain reuses
the same proofs and has no time measurements. The setup column repeats
one observation per installation. P measures start, append and seal.
AZ measures register and fund for all accounts and excludes test-token
creation, minting and approval. P instead trusts the initial balances.
All costs exclude contract deployment. These initialization scopes serve
different purposes and are reported separately from per-transfer gas.

To compare the storage encodings, sum setup_gas, first_gas and second_gas
for each trial, then subtract the plain total from P at the same width
and trial. For 128 members this difference was +3,004,000 gas in each
of the five trials. Preallocation shifts work to initialization, even
though it brings both individual payments under the smaller budget.
