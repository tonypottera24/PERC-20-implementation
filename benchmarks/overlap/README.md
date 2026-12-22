# Transfers across overlapping public sets

Run from the implementation root with the pinned Noir, Barretenberg and Foundry tools.

    bash scripts/bootstrap_noir.sh
    bash scripts/bootstrap_foundry.sh
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_overlap.py solidity/out/overlap.csv

Add --reuse to run only the EVM and plaintext reconstruction stages with existing
proofs. Use --sizes 4 8 for a shorter run that includes the mixed-width case.
Generation uses a temporary copy of the transfer circuit for each width and
only the selected rows as public inputs. The local test keys and coins are
deterministic and public. Never use them in a wallet.

## Workload

A fresh local Anvil chain uses Cancun, chain ID 31337, the same test address
0x1234 and a 60 million block gas limit. We install the deployed runtime
at this address and initialize it with the original deployer. The constructor
only sets immutables. Each settlement is one separately mined transaction.
The preallocated runs specify a gas limit of 2^24 per call. A control at
width 128 uses a 59 million settlement limit. All initialization calls have
a limit of 2^24.

For each m in 4, 8, 16, 32, 64, 128 the registry has 2m keys. The first
eight accounts are E,A,B,C,D,F,G,H. A and B have 100 units, the rest five.
Positions 8 through 2m-1 extend the sets by parity. All rows are in index order.

| Packet | Reference | Payment | Selected accounts before extension | Additional indices |
|---|---|---|---|---|
| first | Genesis | A pays C 40 | A B C D | Even |
| pending | Genesis | B pays F 10 | B C F H | Odd |
| conflict | Genesis | A pays E 75 | E A F G | Odd |
| again | After first alone | A pays E 55 | E A F G | Odd |
| forward | After first alone | C pays H 25 | E C D H | Even |

Three schedules start from genesis independently. A star marks an expected
TagUsed revert, checked both by read-only call and receipt status.

    interleaved   first pending again forward conflict* first*
    reversed      pending first conflict*
    alternative   conflict first*

The saved packets for again and forward refer to the state after first
alone. They must update the live state after other packets have settled.
For the 16-key mixed run, pending and conflict use the four-member
verifier and the other three use the eight-member verifier. The second
128-member run disables counter preallocation with the same five proofs.
That gives 30 distinct proofs and 8 runs of 11 calls, with 56 successful
and 32 rejected deliveries. Additional read-only checks cover incomplete
and repeated initialization, duplicate keys, unordered or duplicate
positions, changed selection, unknown references and malformed paths.

The driver checks the live root after every call and each newly stored
checkpoint. It reconstructs all leaves with Noir from plaintext balances,
versions and accumulated randomness. This also checks the equality of the
two orders for first and pending. A separate equality check compares
the two storage encodings on every step at width 128.

## Reading receipts.csv

Table 6 filters on mixed=0 and preallocate=1. First is the first row of
the interleaved schedule. Peak is the maximum receipt gas for the width.
The timer covers a fresh Barretenberg prove command with verification
and I/O, excluding compilation, verification key derivation, Nargo witness
generation and settlement. Take the median of five distinct payment names
per width. The time is reused when replaying the same proof. Table 5 has
a different timing boundary and uses the fixed-group contract.

Each row repeats initialization cost and the largest individual initialization
call for its deployment. These include start, batches of at most 32 accounts
and seal. Contract deployment is excluded. The root is the live SHA-256
root after the transaction. Siblings counts the historical frontier hashes.
Proof regeneration can change gas through calldata. Timing and these
deterministic selections do not estimate anonymity, inclusion, or worst-case cost.
