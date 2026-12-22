# Public candidate lists and wallet retries

This experiment separates local transaction observations from calculated
probabilities. It uses synthetic accounts and a local Anvil registry.
No public-chain users or private transaction data are involved.

    export PYTHONDONTWRITEBYTECODE=1
    python3 scripts/test_set_privacy.py
    python3 scripts/benchmark_set_privacy.py solidity/out/sets --model-only
    python3 scripts/benchmark_overlap.py solidity/out/overlap.csv --sizes 4
    python3 scripts/benchmark_set_privacy.py solidity/out/sets

The first two commands use the Python standard library and existing
repository modules. For the full test follow TOOLCHAIN.md first. Skip
the third command if the four-member overlap verifier is already built.

## Local packet experiment

Each of eight test accounts starts with 100 units. Account 1 pays
account 3 one unit in the list [1, 2, 3, 4]. For that payer and version,
there are 35 possible four-account lists and three recipient choices
per list. The harness creates a separate proof for each of the 105
choices. It first checks every alternative by a read-only EVM call
against genesis. The first payment then settles. Each alternative
runs from a fresh copy of that post-state. It must fail with TagUsed
and leave the state root intact. The test reads the membership and tag
from the transaction input returned by the local node. Each observation
compares two packets in isolation, never a cumulative series of retries.

In packets.csv, case rows give the alternative list and synthetic
recipient, whether the recipient matches the original, the equality of
the two tags, the receipt decision and the number of shared accounts.
The recipient is a test label, unavailable to the observer. Repeat uses
the original bytes. Next is a positive control using the next version
and a new list. Its tag differs even though the payer is unchanged.
Neither control contributes to the 105-case distribution. The 15
choices with the original recipient are a subset of the 105 cases.

## Exact model

In policies.csv each row is a calculation under the indicated rule.
An observer sees candidate sets and tag equality alone, with no passive
keys, timing, account histories, wallet identity or amount information.
Payers are uniform unless noted. Participants have distinct roles.

- Single and repeat have one uniform candidate list, observed once or
  retransmitted without changes.
- Redraw keeps the same uniformly chosen recipient and payer, but draws
  independent uniform covers.
- Replace keeps only the payer fixed and independently chooses a
  recipient on each draw. It can happen to choose the same recipient.

For registry size n and width m, let t be the number of fixed endpoints,
two for redraw and one for replace. For intersection size j the number
of second lists is C(m-t,j-t) C(n-m,m-j) out of C(n-t,m-t). The mean
and the probabilities of one or two common accounts are reported. A
singleton determines the payer under replace. Two common members under
redraw leave the roles exchangeable. The best single payer guess averages
1/j over intersections. Redraw gives the same marginal probability for
the recipient. Under replace, if the lists differ, each member of a
given list outside the intersection has probability 1/(m-1) of being
that payment's recipient. Common members have probability (1-1/j)/(m-1).
For equal lists each recipient candidate has probability 1/m.

The skewed first-packet column instead gives a known quarter of the
registry three quarters of all payments, with uniform activity within
each class. The weight for a possible payer is its prior divided by
C(n-1,m-1). Sum the largest weight for each possible list. A list
contains a high-activity account unless all m entries come from the
remaining three quarters. This is a sensitivity example.

The independent counting test enumerates every labeled first and second
list with both roles at n=8 and m=4, sums the most likely role counts
per observed list pair, and checks the analytic probabilities. It also
checks the skewed model for every width from two to eight. Neither the
models nor the synthetic calldata estimate field usage or cryptographic
security. A wallet can retain its original packet until settlement.
