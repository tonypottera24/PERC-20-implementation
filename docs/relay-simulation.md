# What the restricted relay simulation proves

A relay that sees a four-account packet and an eight-account packet can
compare tags, run both verifiers, inspect gas and choose which packet to
deliver first. A separate simulation for each width would miss that
comparison. Section 4.4 of the journal manuscript treats the whole registry
as one session. This note spells out the interfaces, games and evidence for
Proposition 1.

## Interface and quantifiers

Fix a chain ID, registry address, ordered enrollment, supported verifier
family and cancellation policy before issuing any packet. Include all
public setup parameters, indexing keys, verifier code and auxiliary
information in the environment's view. A setup the environment already
knows must remain consistent. Assume a certified genesis with bounded
supply, independent keys and no issuer corruption. Genesis can be sampled
given public keys, initial balances and independent coins. The initial
balances are independent of the honest secret keys. A static set C never
pays. Its members' keys, initial balances and changes are exposed.

For each efficient relay A allowed to schedule issued handles, one online
simulator S runs A internally for every efficient environment respecting
these interfaces. Fix polynomial bounds q on preparations and deliveries,
h on unexposed accounts and L on encrypted output challenges. An
environment may respond to all previous public outputs and prescribed
private notifications. It cannot read wallet state, request arbitrary
decryptions, learn new keys, modify calls, or submit proofs of its own.
Assume atomic delivery, sufficient gas and public network scheduling.
Origins, local timing inside the prover and local randomness are private.

| Action | Private operation | Information available to the simulator |
|---|---|---|
| Initialize | Register encrypted balances and zero counters | Public genesis, configuration and the designated passive disclosures |
| Reject preparation | Check reference, sender, roles, funds, ranges, policy and membership | No issued packet. A private rejection can influence later choices |
| Issue | Store the witness-backed request at a fresh opaque handle | Handle, sorted indices, reference number, equality label and changes at selected passive accounts |
| Deliver | Test the recorded version and live funds, then update the ledger on success | Scheduled handle, public outcome and any new record number |
| Redeliver | Retain the original request after delivery | Same packet bytes. A second use cannot settle |

Use one label for each payer and outgoing version across every width and
reference. Number pairs on first appearance. An ideal record number maps
to the initial reference or the winning tag. Network origins and undisclosed
balances are never inputs to the public renderer. The simulator uses a
single proof simulation state, a label table, immutable handle cache and
archive of simulated encrypted trees. Passive ciphertexts encrypt the actual
disclosed changes. Other balance changes and all counter changes encrypt
zero. Calls execute on the simulated public state to generate receipts and
gas. The private ideal ledger separately updates actual balances.

When enabled, cancellation allows the same index checks with amount zero
and a distinct dummy payee. An accepted cancellation changes only the
payer's plaintext counter. A passive party sees a zero balance change.
A wallet pin is an optional local filter in both experiments. The relay
theorem also covers issuers that reveal more than one list for a label.
Their intersection can identify the payer.

## Games for a fixed environment

Measure each transition by the absolute difference in probabilities that
the environment outputs one. All distinguishers inherit the preceding
public history and static disclosures. The bound in Eq. (8) is

    B + ε₀ + q εP(q) + h δ(q) + εE(L).

### Match the real ledger to the ideal rule

Run the honest issuer and real contract, but calculate private replies
from the ideal rule. Test verification locally at issuance without
consuming a tag. Check the public representation and equality of the
delivery decision with the ideal reply. A malformed proof, a failed check
or a reserved zero value raises a distinguished public failure flag.
Stop public simulation on failure with a fixed public response thereafter.
The ideal private interface remains defined. Every subsequent hybrid
uses this same convention. Checks must be computable from the simulated
public state, the release metadata and the ideal public decisions.

Outside real correctness exceptions, authenticated history, correct
encryption arithmetic and fresh nonzero tags imply identical real and
ideal decisions. An authenticated, unused version must equal the live
version. Credits are then the only possible balance changes since that
reference. A successful call marks exactly one pair. An old packet keeps
its original reference. This invariant extends to competing handles,
cancellations and arbitrary interleaving. B bounds the probability of
real exceptions including duplicate keys, tag collisions, invalid roots,
binding failures and failures of completeness. It is not an estimated
number. The exceptional-event cost is charged when entering the monitored
game, before any cryptographic replacements.

### Switch the family setup once

The setup experiment compares the entire real public setup with the
public part of a single simulation setup. Its secret simulation state
stays with the simulator. The distinguishing gap is at most ε₀ even
with the auxiliary information and honest local proving used here.
This hypothesis must preserve consistency among public parameters, all
indexed keys, prover data and deployed verification code. If parameters
are fixed by outside users, the experiment must preserve them as well.
Independent simulated parameters for each width need not satisfy this
requirement.

### Switch one adaptive proof at a time

Fix that simulated setup. The one-challenge experiment answers up to
q−1 adaptive valid statement and witness pairs with simulated proofs.
It receives a further valid pair at a width of the caller's choice and
returns either a fresh honest proof or the next simulated proof.
The proof simulator takes the public statement and its internal state.
The witness is used only to define admissibility and the honest branch.
All queries use the same setup and consistent shared state. Public
proving, verification and any public oracle access remain available to
the caller. Let εP(q) bound the advantage in this experiment. This is
a conditional security property of the whole configured family.

Game j simulates the first j issued proofs. To compare j−1 with j, use
the simulated prefix for the first j−1 requests, challenge issuance j
and generate later proofs honestly. Until this stage ends, the tag and
the encrypted outputs are genuine. A successful delivery therefore keeps
the plaintext witness consistent with the encrypted reference. If the
run stops before j the games coincide. A delivery of cached bytes adds no
proof query. The q gaps sum to at most q εP(q). This argument deliberately
keeps the adaptive simulated prefix in the premise. A standalone guarantee
for one circuit and one isolated proof is insufficient.

### Switch one tag key at a time

The relevant single-key game supplies the public encryption key P = xG.
For the fixed chain and registry, queries on outgoing versions return
either the concrete domain-separated tag under x or a consistent uniform
248-bit value per version. The bound δ(q) must permit q adaptive tag
queries, public evaluation of the hash and the auxiliary information above.

Order the h unexposed keys. At switch i embed P at i, sample the other
key pairs and produce genesis from the public keys and known initial
balances. Use random tables for earlier keys and the sampled secrets for
later keys. Forward version queries for i. At this point every proof
is simulated, encryption needs only public keys and private responses
come from the separate ledger. There is no call requiring x. The total
cost is at most h δ(q).

The concrete circuit uses the first 31 bytes of BLAKE2s over the 16-byte
label PERC20-SPEND-v01 followed by chain, contract, secret and version in
8, 20, 32 and 8 big-endian bytes. The tag excludes the selected width,
roles' local positions, amount and snapshot. These fixed widths make
the hidden frames distinct across versions for a fixed key and domain.

For a separate idealized analysis, replace only the tag hash in the
single-key experiment with a random oracle. Take independent random
tables R on public inputs and U on versions. Form R' by substituting
U[d] at each complete hidden frame for d. Injectivity and independent
uniform sampling preserve the random-function distribution. In the
joint world public queries use R' and tags use R' at the frames. In the
separate world public queries use R and tags use U. Expose the first 31
bytes to the tag caller in both worlds. The two views agree up to the
first public query for any such frame, including a query before issuance.
Thus the single-key advantage is bounded by the probability of that
event in the separate experiment. The probability itself is an additional
obligation. The argument gives no numerical security estimate for BLAKE2s
and does not replace the in-circuit hash or the prover transcript hash.

For q independent random label entries, a union bound for zero values
and collisions is (q + q(q−1)/2)/2^248. This describes a random table
only. It is distinct from B in the original execution.

### Switch the encrypted outputs

For every selected unexposed account, submit the actual balance delta
and zero as a challenge pair, then the actual version delta and zero.
Use a multi-user, adaptive chosen-plaintext experiment with one common
challenge bit and independent fresh nonzero encryption coins. Count two
challenges per selected unexposed account per issuance. L is a worst-case
budget over all branches. Passive outputs remain genuine. Randomized
tags no longer need any encryption secret. Simulated proofs and the
ideal plaintext ledger allow continued requests after a ciphertext
replacement. The total distinguishing cost is εE(L).

### Why a modified statement can be handled

The proof simulator must be a polynomial-time algorithm on all inputs
and may return a failure symbol. The proof challenge assumption only
compares true statement and witness pairs. After that switch a modified
statement might be false. Verification of its simulated bytes is part
of every experiment. Any resulting failure stays in the observed view.
The last experiment exactly uses the ideal leakage and the public
simulator, even on its failure branch. The same sequence of bounds
applies with a test for the failure flag. The ordinary real execution
never emits that special flag. Hence the simulated flag probability
is at most Eq. (8). There is no conditioning on successful simulated
proofs and no second addition of the same budget. This says nothing
about accepting arbitrary false statements chosen outside these games.

## Implementation and proof boundaries

| Component | What was checked | What remains a premise |
|---|---|---|
| PrivateRelay.lean | The live decision and the equality-label cache produce the same public replies for any common deterministic renderer and adaptive finite plan | Fixed renderer coins, authenticated inputs, correct issuance metadata and injective naming |
| PrivateTag.lean | Adaptive agreement outside a frame query and the counting inequality for coupled finite samples | Independent random tables, correct frame parsing and the probability of a frame query |
| PrivateHybrid.lean | Addition of rational distinguishing gaps, including both prefix lengths and the failure test | Each individual cryptographic gap and the identification of the endpoint games |
| PERC20Overlap.sol and benchmark_relay.py | Six VKs in one local registry, issued packet replay, receipt decisions and final roots | Prover and compiler correctness, setup and adaptive proof simulation |

A fixed random tape makes the public renderer deterministic. In Lean the
metadata type is arbitrary, so encoding only the allowed release fields
is a modeling obligation. A name function can extend any finite consistent
assignment of first-occurrence labels. The trace theorem uses one injective
extension. The online simulator needs only the labels already issued.

For independent deployments with disjoint domains and separate setups,
replace one deployment at a time while running the others inside the
environment. Shared public parameters require a single joint experiment
covering every user in scope. This proof establishes conditional, restricted
interactive emulation. It does not establish unrestricted UC or security
under arbitrary external use of a global setup.

The model follows the simulation viewpoint of [Canetti](https://eprint.iacr.org/2000/067.pdf).
The distinction for globally shared parameters follows [Canetti, Dodis, Pass
and Walfish](https://eprint.iacr.org/2006/432.pdf). The tag comparison uses
the [random oracle model of Bellare and Rogaway](https://web.cs.ucdavis.edu/~rogaway/papers/ro-abstract.html).

## Visible notices

Proposition 1 provides private notifications. Section 4.5 separately
considers a visible, fixed-size encrypted vector alongside each issued
call. The base bound alone does not cover this traffic.

An authenticated directory gives each registered account an independent
viewing public key. The private keys for C are disclosed alongside their
ordinary keys. Assume honest issuance, hidden network origins, reliable
delivery of the complete vector, no observable per-account fetches,
correct encryption and decryption, and an ordered, authenticated scan of
successful settlements. Availability and also the association of a vector
with its call are external to the contract. Anyone can construct a sealed
box. An opening check authenticates a value against the chain, never the
identity of its author.

In the monitored real game give private responses from the ideal ledger,
as in the base proof. With a synchronized prior and the original notice,
the local update agrees by Receipt.update_iff and correctness of the
openings. A payer instead uses its winning local record. Account for
any additional real correctness exceptions in B. The environment cannot
inspect local processing of alternative ciphertexts, learn private
openings or submit its own notifications. In the next game replace the
amount in every unexposed slot by zero. For each slot, challenge the
encryption of the actual 40-byte message against its counterpart with
the same public digest and a zero amount. This happens at issuance,
after the call is fixed. Cache and replay the exact vector. Use a
multi-user chosen-plaintext bound εN for at most L/2 such slots across
adaptively requested packets, with the indicated auxiliary information,
independent viewing keys and fresh encryption randomness. Public metadata
and passive amounts remain available. A passive slot is zero or the
already disclosed positive change, even before settlement.

Now the public vector can be computed from the current game's call,
directory, list and passive disclosures. Recompute its digests from that
game's call. The remaining switches are those of Proposition 1, with
the public vector as efficient post-processing. Under these premises the
joint bound is

    B + εN + ε₀ + q εP(q) + h δ(q) + εE(L).

Hybrid.notice_bound verifies the arithmetic only. We have not proved the
encryption premise for the library. Active issuers, missing notices,
or observable targeted fetching are outside this extension. Read the
[benchmark notes](../benchmarks/receipt/README.md) for the exact wire
format, implementation boundary and local delivery method.
