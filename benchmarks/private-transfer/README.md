# Relayed transfer receipts

Run from the implementation root with the pinned tools.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_transfer.py --all
    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_private_transfer.py --all --reuse solidity/out/pool.csv

The first command builds and verifies 19 UltraHonk fixtures for each of
4, 8 and 16 members, and runs the Solidity tests. The second replays
eight schedules per size from the same initial state for that size.
The local Cancun Anvil node uses chain ID 31337 and a 60,000,000 gas
block limit. The harness
installs the verifier-bound runtime at the fixture address 0x1234 and uses
a separate relay. It disables automining, enqueues individual transactions
in each schedule, mines one block and checks transaction indices, receipt
status and the common block hash. Each schedule restores genesis afterwards.
Proof bytes can vary across builds, so calldata gas and block hashes vary.
Exact gas in the manuscript comes from the checked-in receipts.csv. The
receipt field gasUsed is per transaction, including calldata and intrinsic
cost. It excludes genesis and verifier deployment.

A and B start with 100 units each. Every other member starts with 5.
All outgoing counters start at zero. The fixture named first pays 40 from A to C.

| Schedule | Calls in block order |
|---|---|
| payer | B pays C 40 |
| payee | A pays D 40 |
| forward | first, then C pays D 25 from its updated balance |
| repeat | first, then A pays B 55 with its next outgoing version |
| tail | Last member pays 4 to the penultimate member, who sends 8 back |
| shared | first, then B pays C 40 using the same genesis snapshot |
| credit | B pays A 10, first using genesis, then a rejected A payment of 110 using the post-credit snapshot |
| delayed | B pays D 1 eight times, first using genesis, then a rejected A payment of 80 using the eighth snapshot |

Each size yields 23 receipts, including two expected rejections.
The two rejected payments conflict with A's successful payment despite
using a different authenticated snapshot. The Solidity suite also checks
the reverse order. This is a deterministic functional workload with known
test secrets and precomputed proofs. The schedules test which transactions
can settle in one block. They do not measure network timing, live proof
preparation, cryptographic anonymity or anonymity-set size in deployment.
