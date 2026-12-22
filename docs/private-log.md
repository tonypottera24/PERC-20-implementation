# Account transfers without a public selection

Alice can issue one packet to Bob and a competing packet to any other
registered account. Both have the same outgoing tag. The chain receives
the registry root, reference and six output words. The segmented adapter
also exposes two boundary values per segment. The recursive adapter
checks one proof and keeps the boundaries inside the prover. It never receives
a list of accounts selected by the transaction. A single relayer pays
gas. Settlement appends one record regardless of directory size.

This is an experimental transfer ledger with fixed membership. The public
ERC-20 entry points and the [public-list design](relay-simulation.md) are
separate deployments. There is no conversion or exit between them.
The log uses one numerical balance and outgoing version per account.
Credits are summed directly. No coin selection, change output, claim call
or per-credit spent marker is needed. Compare the coin model in
[Zerocash](https://eprint.iacr.org/2014/349) and the recipient affirmation
step in [DART](https://eprint.iacr.org/2025/239).

## Inputs and assumptions

Use a trusted certification process for a complete binary directory with
distinct valid Grumpkin viewing keys Q, fresh independent spending secrets x
and a total initial balance below 2^64. Account holders keep x, the opening
balance and their viewing scalar. All users have the same authenticated
directory and event log. The public relay sees the full transaction, gas,
event logs, ordering and time. Assume private local reads and origins,
honest generation of requests and coins, sufficient gas, finality, an
authentic setup and the verifier matching the directory depth and stride.
We allow static receive-only keys to be disclosed before issuance.

The code is for isolated synthetic experiments. A wallet should never
release the temporary proof inputs or send individual directory lookups
to the relay. Recreating a transaction requires fresh proof randomness,
ephemeral scalars and segment blinds. A byte-for-byte retry uses the
original bytes.

## Encodings

H_j is the first 31 bytes of BLAKE2s-256 on a one-byte domain j and two
unsigned big-endian arguments. Arguments are 31 bytes except for the two
32-byte coordinates in domains 3, 10 and 11. Mask means the low 64 bits
of the truncated digest. These encodings are specific to this prototype.
The spending secret and blinds are independent nonzero 248-bit strings.
Viewing scalars and ephemeral scalars are uniform nonzero Grumpkin scalars.

| Domain | Left | Right | Result |
|---|---|---|---|
| 1 | x | initial balance | funding commitment A |
| 2 | A | H_3(Q) | directory leaf L |
| 3 | Q.x | Q.y | hash of viewing key |
| 4 | left child | right child | directory parent |
| 5 | x | chain ID times 2^160 plus contract address | deployment key k |
| 6 | k | number of prior debits d | tag T |
| 7 | k | credit commitment C | debit mask |
| 8 | recipient leaf | H_9(salt, value) | C |
| 9 | salt | value | inner credit commitment |
| 10 | Z.x | Z.y | credit salt |
| 11 | Z.x | Z.y | recipient mask |
| 12 | H_13(L, blind) | balance times 2^64 plus d | private state commitment |
| 13 | payer leaf | fresh blind | inner boundary commitment |

The payer proves both directory paths, opens its own funding commitment,
and proves all outputs. For fresh e, let R=eG and Z=eQ for the recipient.
The sole event contains the tag, C, the debit amount XOR its mask, R.x,
R.y and the amount XOR its recipient mask, plus the position and digest.
Only the intended viewer should recover a credit opening. A wallet tries
Z=yR on every confirmed event, unmasks the amount and checks C against
its own leaf before counting the payment. A zero credit can also be
recognized by the corresponding viewer. All six words are public proof
outputs. The notification is in the same transaction and the SHA-256 chain
needs only the three fields used by later payment proofs.

Starting at a zero digest, hash the previous 32-byte digest, T and C as
32-byte words and the masked debit as eight bytes. Keep the first 31 bytes
of SHA-256 as a big-endian integer. The [circuit](../noir/private_log/src/main.nr)
uses two compression blocks with standard 832-bit length padding.
[Solidity](../solidity/src/PERC20PrivateLog.sol) and the
[local wallet](../scripts/log_wallet.py) use the respective SHA-256 libraries.
Each successful call extends the current digest, including payments
authorized at older heights. Digests and spent tags are retained.

## Continuity and accounting

At each record first compare its tag with the scanning wallet's expected
next tag. A match obliges subtraction of the unmasked debit and a version
increment. Independently, a positive credit requires a valid opening to
that wallet's leaf at that position. A missing credit can decrease the
available amount or cause a range check to fail. Each record is visited
exactly once. Except for reserved values and collisions, even a zero debit
advances the version. A later credit leaves an existing proof valid. A
later debit consumes its tag. A receipt for a rejected call has no record.

In the segmented adapter a reference h at stride w needs max(1,ceil(h/w))
proofs to the same verifier in one transaction. Each public statement is

    chain, contract, directory, start, end, prefix[start], prefix[end],
    before, after, tag, credit, masked debit, R.x, R.y, masked notice

Each intermediate segment spans w records. The final segment can be empty
only at genesis. A fresh commitment to the same leaf, balance and version
links adjacent segments. Zero is reserved for genesis and the final output.
Only the last segment emits payment words. The contract authenticates both
prefixes, enforces canonical order, matches links and checks the final tag.
Soundness requires binding of the directory, links, credit commitments and
prefix digests, knowledge soundness for the composed proofs, correct group
arithmetic, valid enrollment and collision-free tag naming. The Lean proof
starts after these checks have been abstracted.

## One proof per settlement

At stride w a long prefix can eventually make a segmented call too large
for one transaction. The [recursive adapter](../solidity/src/PERC20RecursiveLog.sol)
has two immutable verifiers and selects one by the certified stride and
public reference height. Both routes use exactly eleven public words.

    chain, contract, directory, height, digest, tag, credit, masked debit,
    R.x, R.y, masked notice

For h at most w, insert zero for start, prior, before and after to call
the original verifier. Otherwise the EVM verifies one final proof. It
checks the reference digest in storage at h and appends to the live head
after checking tag freshness. All preceding digests are authenticated
inside the proof by the same hash chain. Storage still grows by two
entries per accepted call. The full history must remain available.

The [builder](../scripts/recursive_log.py) uses the payment relation
above as a private function in three [Noir wrappers](../noir/private_log/recursive).
Setup compiles them in the following order for one depth and stride.
It uses the [Noir recursion interface](https://noir-lang.org/docs/libraries/standard_library/recursion)
with the [pinned backend's proof type](https://github.com/AztecProtocol/aztec-packages/blob/v5.0.0-nightly.20260522/barretenberg/noir/bb_proof_verification/src/lib.nr).
The first two wrappers use the noir-recursive target. The finalizer uses
the evm target. For this toolchain the inner proof has 458 field elements.
The inner statement has 122 words.

    chain, contract, directory, end, digest, outgoing link,
    step verification key (115 words), step key hash

1. The base starts at genesis. It proves a full block with a nonzero
   outgoing link. The last 116 words are zero.
2. A step proves one more full block. It checks its predecessor on the
   same domain and directory, the exact starting position, prior digest
   and incoming link. At start w it requires the compiled base key and
   zero family fields. Above w it requires the step key and hash carried
   unchanged in the predecessor statement. The full verification key
   witness must equal the selected key in every field.
3. The finalizer pins both compiled keys and hashes. It performs the
   same predecessor check and processes between one and w events. Its
   outgoing link is zero. Only this wrapper emits the six payment words.

Thus the step can refer to its own key without embedding that key in
its source. The finalizer fixes it after compilation. Following accepted
predecessors decreases the height by w at each step until the base.
For h greater than w this yields k full blocks with k*w < h ≤ (k+1)*w
and one final block. This reasoning assumes recursive knowledge soundness
for the depth used, valid setup, binding links and binding history
digests. Verifying a Noir witness alone does not establish proof validity.
The harness runs native verification on every new recursive proof and
checks the outer proof again through Solidity.

The original segmented witness builder caches at most two recent checkpoints per domain,
directory and payer in one prover instance. A checkpoint stores the end
height and digest, link, blind and proof. A new request matches the
domain, account, height and digest before resuming. It always reproves
the full block nearest the finalizer with a fresh link, even on a cache
hit. A retry reuses the entire packet. Inner proofs and their inputs stay
local. Cache loss causes a cold rebuild. This first implementation scans all h events on each issuance.

## Incremental synchronization

The [streaming wallet](../scripts/incremental_log.py) uses the same
Noir circuits, contract and payment statements. It takes an enrolled
wallet, authenticated directory, matching prover, stride and curve
helper. The caller supplies a contiguous sequence of finalized events
and the confirmed starting and ending heads. A head consists of the
height and log digest. A digest authenticates T, C and D. It does not
include R or V, so the wallet must obtain the full notices from authentic
finalized receipts. A reorganization requires returning to a consistent
saved head or replaying from genesis.

The private state at height h consists of an optional certificate for k
full blocks, its opening and cursor, and a suffix of r records with the
corresponding credit openings and cursors. Initially k and r are zero.
Here h = kw + r. The suffix has at most 2w records, and r > w whenever
k is positive.

1. Decode the new events in batches of at most w. Apply each debit and
   credit in order. If the suffix would exceed 2w, certify its oldest w
   records, advance the boundary and discard just those w. At most one
   such shift occurs per batch. Install the result only if both positions,
   the event count and the final digest agree.
2. At payment time form witnesses from retained openings. When h exceeds w,
   prove one full block with a fresh blind, followed by the final segment.
   Otherwise use the original direct circuit. A new issuance never reuses
   the immediate predecessor of the final proof. A byte-identical retry
   needs no new issuance.
3. To resume after a restart, authenticate and decrypt the saved state.
   Check the independently supplied saved head, account, directory,
   domain, stride and verification keys. Check the boundary opening and
   reconstruct the retained cursors using the stored openings. No prior
   Diffie–Hellman evaluations are needed. A certificate was verified at
   creation and is checked again when used inside a proof.

With fixed stride and directory the wallet decodes exactly the new
events. After initial filling, each w more events cause one new prefix
proof. The first appears at 2w + 1. The cost of that event can dominate
an otherwise inexpensive batch. Payment proving performs one or two
circuit calls at any height, with a fixed deployment profile. Directory
storage, event availability, key custody and the global ledger remain
separate costs.

The prototype uses [PyNaCl SecretBox](https://pynacl.readthedocs.io/en/latest/secret/)
with a separate caller-held random key. It writes a private temporary
file and replaces the prior file atomically. The encrypted file holds
a profile binding, offset, boundary cursor, up to one prefix certificate
with its link and blind, and eight 32-byte words per retained event.
With the pinned proof encoding the total length is 200 + 256r bytes,
plus 14,720 bytes when k is positive. The caller keeps an independent
record of the expected finalized head. Encryption by itself cannot tell
whether a valid older file is current. No cache key, secret scalar,
directory or prover workspace is included in that size. Prover scratch
files must stay local. The experiments use temporary, synthetic keys and
do not implement production key management or a finality service.

The [live trace](../scripts/benchmark_wallet_boundaries.py) provides a
working example. The wallet API separates the external receipt source
and local key store from the proof workspace.

```python
wallet = IncrementalWallet(owner, directory, curve, prover, stride)
if saved_head is not None:
    wallet.restore(cache_key, cache_path.read_bytes(), saved_head)
start = wallet.state.head
wallet.sync(start, new_finalized_events, confirmed_end)
wallet.save(cache_path, cache_key)
proof, public_inputs, witness_ms, prove_ms = wallet.prove(
    recipient, amount, direct_prover
)
```

Here saved_head and confirmed_end are authenticated Head objects.
new_finalized_events yields only records after start through confirmed_end.
Keep the expected head independently of the file. direct_prover is a local
callback for a single segment, as in the probe. Payee and amount stay
local. Send only the returned proof and public inputs through the relay.
Issuing a proof does not count as a debit. The next sync must include
the actual finalized record if it settles.

The [Lean model](../lean/Perc20/PrivateIncremental.lean) tracks the
meaning of the saved boundary using a ghost prefix. See the
[measurement guide](../benchmarks/private-log/incremental.md) for the
roles of the full scan, private proof construction and EVM checks.

## Deferred prefix generation

A current displayed balance and a current proving window have different
costs. [DeferredWallet](../scripts/deferred_log.py) keeps the standard
window at a finalized height a, a separate cursor at the latest observed
height h and two local SHA-256 digests. Each pass hashes the six
32-byte event words in order, starting with 32 zero bytes at the last
common head. A partial refresh advances a without resetting either
digest. The cursor holds balance,
outgoing version and the ordinary log prefix. The observation loop takes
at most w new records per batch and discards the temporary openings.
It performs no prefix proving. The wallet still needs to see every event.

A view is sufficient for a balance display. To issue a packet the wallet
must advance the proving window through h. It streams the same full events
from an authenticated, private source, builds any missing certificates
and checks the resulting cursor, finalized head and local event digest.
Only then does it install the fully refreshed window and reset both digests.
The chain digest omits the notice fields, so the local digest also checks
that the replayed notices match those observed. It cannot establish that
the original observations were authentic. A failure leaves the saved
window unchanged. After a successful refresh, a failed final proof need
not discard the refreshed window. Call methods serially on a wallet and
its proof workspace. A background task can schedule a refresh between
observations. The pending_blocks property exposes the number of persistent
proofs still needed. A scheduler can use this to trigger a background
refresh. Even with a count of zero, replay is required if saved and head
differ.

```python
wallet = DeferredWallet(owner, directory, curve, prover, stride)
wallet.observe(wallet.head, new_finalized_events, confirmed_end)
sealed = wallet.seal(cache_key)
# After restart the expected head comes from independent trusted state.
wallet.restore(cache_key, sealed, confirmed_end)
# Optional background work, serialized with other calls.
wallet.catch_up(finalized_events_between(wallet.saved.height, wallet.head.height))
wallet.observe(wallet.head, next_events, next_head)
# Replay only the events since the last completed refresh.
proof, inputs, witness_ms, prove_ms = wallet.prove(
    recipient, amount, direct_prover,
    finalized_events_between(wallet.saved.height, wallet.head.height),
)
```

Here finalized_events_between(a, h) takes integer heights and yields
the authenticated records after a through h. Persist the encrypted
bytes atomically and keep the key separate. Witness and proving times returned by prove concern the
final payment after catch-up. Measure the whole call for readiness.
The wrapped cache uses the underlying encrypted window, a header and
an outer SecretBox envelope binding both heads and the view. A partial
refresh adds 32 bytes for the digest through the processed height.

Write K(h) = max(0, floor((h−1)/w)−1), with K(0) = 0. A successful
refresh builds K(h)−K(a) persistent proofs. Summing across refreshes
telescopes. At common final height h, all schedules reaching h have
built the same K(h) persistent proofs, excluding failed attempts, cache
loss and fresh proofs used to issue payments. Observation costs O(h−a)
over the gap and deferral requires O(h−a) additional event reads before
payment. The wallet retains O(w) private history independently of the
gap. A missing receipt prevents refresh. Download timing or a visible
request range can disclose a return to spending. The relay model assumes
private reads and excludes local preparation time. With those assumptions
and the same public schedule, a refresh is local, changes no ledger data
and yields the same authorization and label. The online proof still
requires simulation of the full outer statement, including correlations
from repeated use of a checkpoint. See the [Lean model](../lean/Perc20/PrivateDeferred.lean)
and [measurements](../benchmarks/private-log/deferred/README.md).

## Limiting replay before payment

A wallet that only displays a balance can postpone all proving. A payer
can instead choose how many persistent proofs may remain unfinished at
the end of each update. Let w be the stride, a the height processed by
the proving window, and h the observed height. The certificate itself
ends earlier, at w K(a). For a finite nonnegative integer L, advance
the window to t = max(a, h − Lw). Use None to leave it unchanged.

```python
# Apply incoming finalized events. Run maintenance between observations.
wallet.observe(wallet.head, new_events, confirmed_head)
stats = wallet.maintain(2, authenticated_head_at, finalized_events_between)
cache_bytes = wallet.seal(cache_key)  # persist atomically

# On return, use a trusted observed head and the rest of the same receipts.
wallet.restore(cache_key, cache_bytes, confirmed_head)
proof, inputs, witness_ms, prove_ms = wallet.prove(
    recipient, amount, direct_prover,
    finalized_events_between(wallet.saved.height, wallet.head.height),
)
```

Here authenticated_head_at takes an integer height and returns an
independently authenticated Head. The callback for maintain takes two
integer heights and streams complete, authentic receipts in the half-open
range (a, t]. Use private reads. The caller chooses
when to schedule maintain. Serialize it with observation and payment.
It does not start a concurrent worker. A completed call may advance only
part of the observed range. The cursor for display remains current.

Every intermediate advance checks height and public prefix. Two rolling
digests let the wallet compare all six event words, including notices,
across the two passes before any payment. A partial refresh persists its
running replay digest in the authenticated encrypted cache. At the full
observed height the wallet checks the balance, version, head and complete
digest and resets both running digests. A failed update leaves the last
installed state in place. If a source has supplied inconsistent notices in
an earlier partial refresh, resume from a trusted state before that refresh
or reconstruct from genesis with authentic events. The digest comparison
cannot establish authenticity of the event source.

At the observed height after successful maintenance, the exact number of
records still to read is min(h−a, Lw). The number of persistent certificates
still due is min(K(h)−K(a), L). Shifting back a multiple of w reduces
K by that many blocks, saturating at zero. The result holds even if the
wallet changes the limit, skips updates or restarts from a consistent
cache. A lower limit requires completing the new maintenance step first.
The bound excludes the one or two fresh issuance proofs. It applies to the
processed head. Events arriving after that head, cache loss, unavailable
receipts and unfinished updates are outside it.

With trusted reads, the two running digests cost constant space. The
proving window still keeps at most 2w records. Changing L changes when
those records are processed. Every policy that completes the same history
from genesis builds K(h) persistent certificates. This count excludes
failed attempts. See the [Lean results](../lean/Perc20/PrivateLag.lean)
and [five-policy experiment](../benchmarks/private-log/lag/README.md).

## Online simulation for the recursive log

The security question is whether the relay needs future delivery decisions
to reproduce a session. The following claim concerns a single log under
the interface below. This is a restricted use of the real and ideal
execution framework of [Canetti](https://eprint.iacr.org/2000/067).
The list contract has its [own interface](relay-simulation.md).

### Session and ports

Fix the session identifier, chain, contract, authorized verifier family,
stride, authenticated public directory and public enrollment distribution.
Honest wallets have the certified openings. Enrollment is trusted.
Hidden spending and viewing keys are independently sampled and stay
private. Before the session, the relay may receive the private inputs
of a fixed set of receive-only accounts. No member of that set issues
a payment. All issued packets come from honest wallets using independent
fresh coins. Application requests, refusals and per-wallet updates use
private channels. The relay can interleave issues and deliveries, keep
packets indefinitely, schedule a competitor first and repeat a packet.
Its interface does not permit modifying packets or injecting new calls.

The environment may base its next action on prior outputs and updates.
It does not get private witnesses, secret wallet state or a record of
local proving work. Treat timing, fees and other externally chosen
scheduling inputs as public. Network origins, directory reads and local
cache accesses must remain private. The ledger provides atomic ordered
settlement with finality and adequate gas. Assume complete authenticated
event access, full openings and enough numeric and storage capacity
throughout the execution. An older request may require rebuilding
state from the log. No running time or inclusion deadline is promised.

### Ideal log

Keep a private archive indexed by the number of successful deliveries,
starting at zero. Each record holds the balance and outgoing version of
every account. Keep a table indexed by request handles.

1. On an authenticated offer (j,h,s,r,v), check that j is unused, the
   archive contains h, the two accounts are enrolled and distinct, s is
   active, the outgoing version can advance and the nonnegative amount
   is affordable at h. A failure is returned privately without reserving
   a handle. On success cache the request and version. Assign an opaque
   equality label on first occurrence of that payer and version. Reveal
   j, h and this label. Reveal the payee and amount exactly when the
   payee is exposed, even if v is zero or the packet never arrives.
2. The relay can request delivery by handle. An absent handle gives an
   interface refusal without an EVM transaction. For an issued handle,
   compare the stored payer version to the live version and check live
   funds. If accepted, move the amount, advance the payer version even
   on cancellation and append the successor at the next height.
   Each wallet may receive its own new balance and version privately.
   Release the decision and new height on success, or failure with the
   unchanged height. Retain the cached packet for retries.

There is no public admission list, private witness or future decision
sequence in the leakage. Handles are application identifiers. The labels
are consistent equality names, without account information.

### Simulator and conditional claim

For every efficient scheduling relay, the same online simulator works
for all efficient environments with those ports. The absolute difference
between their real and ideal output-one probabilities is bounded by

    E_L = B_L + epsilon_Z + epsilon_F + epsilon_D + epsilon_C.

All terms cover the complete adaptive session, auxiliary inputs and
prior disclosures. The simulator runs the relay internally. It starts
from the public directory and passive inputs with simulated proof setup.
Maintain the contract state and all historical public digests locally.
On issue map the label to a lazy random 248-bit tag and choose a fresh
uniform debit word. Generate a real ephemeral public point. For an exposed
recipient use the disclosed opening to compute C and V as usual. For an
unexposed recipient commit to a fixed valid leaf and amount with fresh
salt and choose a uniform notice word. Simulate a proof for the assembled
statement at the supplied reference and cache the complete packet.
The verifier route is public from the reference and stride. Reproduce
the receipt, gas, public state and digest by executing that cached call
on delivery. A retry uses the same bytes. The simulator computes the
expected decision from its handle cache and used labels.

Monitor malformed or rejected proofs at issue, reserved values,
unintended tag collisions, repeated credit commitments on fresh issues
and disagreement with the ideal decision. Carry a visible failure
outcome through the comparison. Exact retries never count as new issues.
The monitor is restricted to observable checks after the initial
correctness step. Private setup, binding or correctness exceptions in
the original execution are charged to B_L by coupling.

1. Replace private responses by ideal ledger replies. For full openings,
   every settled debit advances exactly one version. An admitted historical
   request is affordable at its reference. Until another packet with
   that payer version settles, only credits can change its funds. Once
   such a packet settles, that label stays spent. Thus live eligibility
   agrees with an unused issued label. Induction covers refusals, stale
   offers, reordered payments, cancellations and retries. Charge B_L for
   deviations from the required correctness and binding conditions.
2. Use one adaptive simulation of setup and proofs on true statements
   at cost epsilon_Z. This premise includes the direct and recursive
   branches, verifier keys, accumulation data and correlated witnesses
   from repeated private checkpoint use. Keep the simulator defined
   on every input in subsequent experiments, including false statements.
   A simulated verification failure remains observable.
3. Under joint pseudorandomness given enrollment commitments, replace
   tags and debit masks by independent random tables per payer and
   domain at cost epsilon_F. Repeated versions retain their tag. Each
   fresh credit commitment gives a new debit pad until the monitored
   repeat event. The masked debit is now uniform.
4. Given the public directory, passive secrets and ephemeral public
   point, replace the two shared-point hash outputs for each hidden
   recipient by independent random strings. Charge epsilon_D for this
   multi-user hashed Diffie–Hellman premise. The notice is now uniform
   and the credit commitment salt independent. Leave exposed notices
   unchanged.
5. Use adaptive hiding of the salted credit commitment at cost epsilon_C
   to substitute the fixed leaf and amount for hidden recipients.
   Recompute public digests and all subsequent simulated statements
   from the current bytes in every experiment.

The final process is exactly the simulator. Each adjacent gap is for a
test of the full interaction, including any monitored failure. Summing
gaps proves the claim and also bounds the probability of the special
failure output absent from the real interface. No proof of the concrete
backend premises or numerical security estimate follows from these
experiments.

For two legal histories with the same public setup and scheduling
inputs, handles, heights, equality pattern and exposed notices, couple
the ideal executions using the same renderer coins. The cache determines
all decisions. With a uniform challenge bit, the relay's guessing
advantage is bounded by half the sum of the two gaps to this common
view, at most E_L when each has that bound. This corollary fixes the
same public inputs at each step. It does not condition on identical
random gas usage or proof bytes. A private response can change a later
application action and thus change what becomes public.

For independent sessions with separate keys, setup and domains, replace
the sessions one at a time within the environment, summing the session
bounds. No claim covers shared global setup without a joint simulation
premise, arbitrary issuers, adaptive corruption, or general UC security.

The [Lean session model](../lean/Perc20/PrivateLogSession.lean) checks
the decision and response equalities for a common abstract renderer and
the addition of assumed gaps. The [recursive measurements](../benchmarks/private-log/online.md)
test structural projections separately from the proof assumptions.
