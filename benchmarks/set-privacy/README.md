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
The eligible column records a separate pre-release outbox check. Only
three alternatives pass the pin. The unfiltered EVM experiment still
executes all 105 cases. The next-version control has no screening result.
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
security.

## Pinned list and recipient choice

In pinned.csv a payment on a fixed list of m accounts leaves each role
uniform at 1/m for a fixed number of emissions under the symmetric model.
The list stays the same even for a freshly proved replacement. An independent
target uniform among the n-1 nonpayers belongs to that list with probability
(m-1)/(n-1). A target required to differ from the original recipient has
probability (m-2)/(n-2). This measures who can be selected locally.
Execution still depends on funds, ordering, inclusion and finality.
For n=256, m=4 the two fractions are 3/255 and 2/254. A cancellation has
no economic recipient. Public timing, list choice across versions, unequal
priors or a known reason for competing may reveal more.

## Durable outbox and optional cancellation

    python3 scripts/test_private_wallet.py
    python3 scripts/benchmark_wallet.py solidity/out/sets/wallet.csv

Use a private local SQLite file for each chain, registry and payer. The
wallet is a research component for synthetic calls. It assumes all writers
coordinate through that file, a trusted local prover and a trusted view of
finality. It does not protect against rollback, state loss, forked copies,
an independent signer or a prover that sends drafts outside the outbox.
Never reinitialize a missing file at a potentially disclosed version.
The database contains linkable metadata, retrievable calldata and handles.
Keep it private. The signing secret is supplied to the prover separately.

1. Provision once with create at a known unused version. Supply tag_for as
   a trusted local callback for that payer and domain. Prepare any number
   of private drafts. Discarding an undisclosed draft needs no transaction.
2. Call release before giving a packet to the relay. The outbox checks
   canonical calldata, domain, payer membership and the expected tag. It
   records the call, including its ordered indices, and a local handle in
   one transaction. The registry verifies proofs. Prefer an opaque local
   handle per intent. The default handle is the calldata digest.
3. Use retry for identical bytes. A pause suppresses local retries but
   leaves existing copies valid. A timer, crash or incoming credit cannot
   free the version. A new proof requires explicit competition on the same
   list. Only the latest call is retained for retry. The outbox retains
   digests of all competitors so that any one can be recognized later.
4. Call advance with a trusted callback taking the tag and returning None
   or the finalized checkpoint and successful calldata from this registry.
   An unknown winner, missing root or callback failure leaves the pin intact.
   The last_result method returns the confirmed version and winning handle
   even after restart. Reconcile it before issuing any further payment.

The default verifier requires positive payments. For the separate experiment
setup_noir copies cancellation.nr to mode.nr in a temporary circuit and
installs its verifier in a fresh local registry. Zero still requires payer
authorization, a distinct dummy recipient, an unexhausted counter and a
fresh tag. It changes no plaintext balance. It consumes the version only
if it settles first. Cancellation does not undo an accepted payment.
Withholding all calls can prevent progress indefinitely.

The wallet.csv rows cover every permutation of pay (40 units to account 3),
change (15 to account 4) and cancel on [1,2,3,4]. In each run a 30-day
local clock advance, restart and 10-unit credit precede delivery. From
110 the payer retains 70, 95 or 110. Only the first contender succeeds.
A valid alternative on [0,1,5,6] is withheld locally. After simulated
finality a new proof pays 20 on that list with a fresh tag. Each order
reuses the same three original proofs. For all 30 receipts the harness
checks the live root and checkpoint against an independent reconstruction
from plaintext balances, counters and accumulated test coins. Gas may
vary with proof bytes. The six orders are exhaustive permutations of
one fixture, so the frequency of winners is not a forecast.

## Known receive-only keys

    python3 scripts/test_passive_privacy.py
    python3 scripts/passive_privacy.py solidity/out/passive.csv

The passive.csv file contains 390 policy evaluations. Fix c of n accounts
as receive-only before sampling. The model uses equal funding, the same
reference and the same positive amount twice. The observer sees both
lists, their common label, the policy and each selected passive credit
at issuance. Choose a uniform payer outside the passive set C and a
uniform first recipient among all other accounts. Pin repeats the exact
packet. Redraw keeps the roles and samples covers again. Replace keeps
the payer and chooses a new independent recipient, possibly the same one.
Timing, cancellations and reasons to replace a payment are outside this
calculation.

Let u count active accounts in the first list S and k count active
accounts common to S and T. Exchangeability gives payer success 1/k.
A first positive passive credit identifies that recipient with certainty,
an event of probability c/(n-1). Otherwise recipient success is 1/k
for Pin or Redraw. Under Replace, conditional on the payer, each of
the other u-1 active members is equally likely to receive the first
payment. An active member absent from T cannot be the payer. Guessing
one gives success 1/(u-1) if u exceeds k. If u equals k the marginal
is uniform on all u. This hidden branch requires u at least two.

For Pin and Redraw condition on recipient exposure and intersection
size j. Sample the j-2 shared covers uniformly from the n-2 remaining
accounts. For Replace sample m-1 members from the n-1 nonpayers.
Among those u-1 active members, k-1 also occur in the second sample.
Given u, exposure of the first recipient has probability (m-u)/(m-1).
All hypergeometric weights use exact rational arithmetic. Only the CSV
output is rounded. The enumerator groups 812,313 labeled histories
by observation for every width from two through n at n from two to
seven, plus width four at n equal to eight, for every c from zero to n-1.

The recipient_guess column averages across exposed and hidden first
recipients. hidden_recipient_guess conditions on the latter and is blank
if that event has probability zero. unique_payer is the chance of k=1.
For n=256, c=64 and m=4, a pinned first list identifies the payer when
all three other positions are passive, with probability 1.53 percent.
Pinning prevents further narrowing by list intersection.
