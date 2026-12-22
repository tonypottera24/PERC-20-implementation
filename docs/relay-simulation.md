# What the restricted relay simulation proves

A relay that sees a four-account packet and an eight-account packet can
compare tags, run both verifiers, inspect gas and choose which packet to
deliver first. A separate simulation for each width would miss that
comparison. Section 4.5 of the journal manuscript treats the whole registry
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
balances are independent of the honest secret keys. Fix C before
enrollment. These accounts never pay. Their account
and viewing secrets, initial balances and credits are exposed. Use a
separate, authenticated viewing key for every wallet. Assume reliable
broadcast of the whole notice vector alongside every issued call.
Reads and network origins are private. Timing and fees are public
scheduling inputs, not functions of unmodeled secret computation.

For each efficient relay A allowed to schedule issued handles, one online
simulator S runs A internally for every efficient environment respecting
these interfaces. Fix polynomial bounds q on preparations and deliveries,
h on unexposed accounts. Count only issued handles against the proof
budget. Private refusals consume polynomial local work. An
environment may respond to all previous public outputs and prescribed
private notifications. It cannot read wallet state, request arbitrary
decryptions, learn new keys, modify calls, or submit proofs of its own.
Assume atomic delivery, sufficient gas and public network scheduling.
Origins, local timing inside the prover and local randomness are private.

| Action | Private operation | Information available to the simulator |
|---|---|---|
| Initialize | Register encrypted balances and zero counters | Public genesis, directory, configuration and the designated passive disclosures |
| Reject preparation | Check reference, sender, roles, funds, ranges, policy and membership | No issued packet. A private rejection can influence later choices |
| Issue | Store the witness-backed request at a fresh opaque natural-number handle j | Handle, sorted indices, reference number, equality label and changes at selected passive accounts |
| Deliver | Test the recorded version and live funds, then update the ledger on success | Scheduled handle, public outcome and record j+1 on success |
| Redeliver | Retain the original request after delivery | Same packet bytes. A second use cannot settle |

Use one label for each payer and outgoing version across every width and
reference. Number pairs on first appearance. An ideal record number maps
to the initial reference or the winning tag. Network origins and undisclosed
balances are never inputs to the public renderer. The simulator uses a
single proof simulation state, a label table, immutable handle cache and
archive of simulated encrypted trees. Passive ciphertexts encrypt the actual
disclosed changes. Other balance changes and all counter changes encrypt
zero. For each selected index seal its passive credit or zero, binding the
index to this simulated call. Cache and replay the exact call and vector.
Calls execute on the simulated public state to generate receipts and gas.
The private ideal ledger separately updates actual balances.
Record zero is genesis. At issue check the sorted injection of both
distinct roles, certified reference, supported verifier, authenticated
ownership, 64-bit bounds and affordability at the reference. Require
a nonpassive payer with room for a counter increment. Reject duplicate
handles privately. Rejected deliveries leave the ledger unchanged.
An unknown handle returns a public refusal without executing calldata.
A success records the new snapshot at j+1, associated with the winning
tag on-chain. Each wallet learns its own updated numerical pair after
finality. Applications can branch on public outputs and private replies.
The relay sees only the event projection, not wallet replies.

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

    B + εN(q) + ε₀ + q εP(q) + h δ(q) + εE(3q).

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

### Visible notices

A [sealed box](https://pynacl.readthedocs.io/en/latest/public/#nacl-public-sealedbox)
provides no evidence of who authored its contents. Section 4.4 checks
the value using the authenticated ledger. For a nonpayer, correct opening
of the change and live row gives agreement by Receipt.update_iff. A
payer uses its matching local winning call. Require honest issuance,
reliable association and delivery, in-order finality, and no observable
per-account fetches or decryption requests. Include real correctness
exceptions in B. Exposed credits are visible immediately, even before
the relay decides whether to submit the packet.

In the monitored experiment private replies already come from the
ideal ledger. Sample all account keys. An adaptive multi-user encryption
challenger supplies the hidden viewing public keys. Generate passive
viewing keys locally. After fixing each call, submit only the unexposed
positive recipient slot, if present, to a left-or-right oracle with
one common private bit. Its 40-byte alternatives contain the identical
call-and-index digest followed by the actual credit or zero. All zero
slots and all passive slots can be sealed directly using fresh coins.
An exposed recipient or a cancellation needs no challenge. The relay
never learns which slots the reduction submitted. An exact retry uses
no new randomness. At most q challenges cost εN(q).

After this switch all notices can be generated from the public
call and permitted credits. Recompute the digest from the call of
the current game, including its proof bytes. The environment never
gets to ask a hidden recipient to open a replacement box. Subsequent
private replies continue to use just the ideal ledger.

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

Now embed the account-encryption challenger's public keys at all
unexposed positions. Sample the passive secrets locally and encrypt
known initial balances and counters. Proofs are already simulated,
tags use independent tables, and private replies come from the ideal
ledger. No unexposed secret is needed. For each issued packet submit
pairs of the true nonzero hidden changes and zero, encoded as group
elements, to a second adaptive multi-user left-or-right experiment.
Use one common challenge bit for this game and the required independent
nonzero coins. Locally encrypt passive changes and all unchanged zeros.
Use the resulting ciphertexts to update the live archive and therefore
all subsequent references.

| Case | Notice queries | Account ciphertext queries |
|---|---:|---:|
| Hidden positive payee | 1 | 3 |
| Exposed positive payee | 0 | 2 |
| Cancellation | 0 | 1 |
| Delivery or retry alone | 0 | 0 |

A positive payment changes the payer's balance and counter. The payee
adds one further balance challenge only if unexposed. A cancellation
changes only the payer's counter. Thus εE(3q) suffices. This counts
nonidentical challenge pairs. Computation, ciphertext count, slots
and calldata still depend on width. Never reveal the query indices or
timing as additional side information to a relay.

One can also account for these two encryption games using single-user
single-challenge assumptions with the same input distributions and
auxiliary information. Order hidden keys and then the changed slots of
each key by issuance. Two consecutive games differ only at the designated
key's next changed slot. Embed the challenge public key there and encrypt
all other slots locally, using the two games' common choice for each.
If the slot is never reached the gap is zero. There are at most q notice
and 2q account slots per key. With single-challenge gaps a and b this
gives h q a and 2 h q b respectively, at the cost of simulating the
remaining participants. No concrete values for these gaps are claimed.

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
| PrivateSession.lean | Both guards agree on private openings, emitted replies and archives, with typed releases and adaptive plans. Equal public event histories replay identically | Same renderer and coins, authenticated applications and reliable private outputs |
| PrivateSwitches.lean | At most one notification challenge and three account challenges per issue, with the lower cancellation count | The underlying encryption games and hidden challenge positions |
| PrivateRelay.lean | The live decision and the equality-label cache produce the same public replies for any common deterministic renderer and adaptive finite plan | Fixed renderer coins, authenticated inputs, correct issuance metadata and injective naming |
| PrivateTag.lean | Adaptive agreement outside a frame query and the counting inequality for coupled finite samples | Independent random tables, correct frame parsing and the probability of a frame query |
| PrivateHybrid.lean | Addition of rational distinguishing gaps, including both prefix lengths and the failure test | Each individual cryptographic gap and the identification of the endpoint games |
| PERC20Overlap.sol and benchmark_relay.py | Six VKs in one local registry, issued packet replay, receipt decisions and final roots | Prover and compiler correctness, setup and adaptive proof simulation |

A fixed random tape makes the public renderer deterministic.
PrivateSession specializes the generic PrivateRelay renderer. It derives a header from the actual
reference, injection, passive set and amount. A slot is an index and
either a passive numerical credit (including zero) or no disclosure.
The public packet type can carry the call and notice vector. An adaptive
plan may use its private wallet replies, while the replay never sees
them. Theorems are pathwise with a common renderer. They do not identify
the real and simulated cryptographic algorithms.
A name function can extend any finite consistent assignment of first-occurrence labels. The trace theorem uses one injective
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

### Concrete configuration

The pinned Barretenberg binary identifies the EVM verifier target as
Keccak with zero knowledge enabled. The [Barretenberg guide](https://github.com/AztecProtocol/aztec-packages/blob/next/barretenberg/docs/docs/getting_started.md)
describes the EVM target. The six-verifier run uses six verification
keys on one chain, and the cancellation experiment uses a distinct
two-verifier deployment. Neither test builds a joint simulation setup
or implements the adaptive proof oracle. The single-key tag premise
concerns the exact unkeyed hash input in the circuit, not the separate
keyed interface described in [RFC 7693](https://www.rfc-editor.org/rfc/rfc7693.html).
In particular, the tag game supplies the related account public key.
The conditional bound does not certify concrete UltraHonk, BLAKE2s,
ElGamal or sealed-box parameters.

See [the mixed issuance experiment](../benchmarks/relay/README.md),
[the receipt format](../benchmarks/receipt/README.md) and the
[passive observer calculation](../benchmarks/set-privacy/README.md).
