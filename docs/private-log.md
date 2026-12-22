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

## Conditional endpoint comparison

Fix the same enrollment, public inputs external to each call and passive
viewing keys in both experiments. A relay may schedule, withhold, reorder
and repeat issued packets. It cannot choose the private randomness,
force a new key disclosure or modify an issued request. Compare jointly
feasible histories under a common schedule with the same public reference
positions, issue and delivery handles, equality pattern of payer versions,
observable decisions, timing and fee inputs. A passive recipient and the
amount it can recover must match even on an unsubmitted packet or a zero
amount. Private feedback to wallets is outside the observer's view.
Chain data such as proof bytes, gas usage and digests are outputs to
simulate. They need not be equal between independently sampled runs.

For either experiment charge a correctness budget for malformed outputs,
invalid enrollment, reserved values, binding failures, repeats of fresh
randomness and unintended collisions including credit commitments.
Carry a public failure indicator through every game. The following
premises include auxiliary data and the full transcript so far.

1. Replace the setup and all proof bytes with one adaptive simulation.
   All statements are still true. Use a total simulator for subsequent
   modified inputs and retain any verification failure in the transcript.
2. For segmented settlement replace each public link by a hiding
   commitment to fixed data, repeating it on both sides of the boundary.
   For recursive settlement there is no separate public link. Step 1
   must cover the entire recursive transcript including any backend
   accumulation data and correlated private witnesses from cache reuse.
   The two histories use the same verifier policy. Timing from local
   cache hits is outside the comparison unless it is matched.
3. Replace the domain-separated tag and debit-mask functions jointly by
   independent random tables per spending key, given its public enrollment
   commitment. Repeated tags preserve only the specified equality pattern.
   Unique fresh C values give independent masks. Sample uniform masked
   debit words from now on.
4. For hidden recipients replace both hashes of the fresh shared point
   by independent uniform strings, assuming multi-user hashed Diffie–Hellman
   pseudorandomness with all public keys and the disclosed passive keys.
   Public R is independent of recipient choice. The notice word now masks
   the amount and the credit commitment has a fresh independent salt.
5. Apply hiding to the salted credit commitments of hidden recipients.
   Generate notices to exposed recipients from the agreed identity and
   value. Rebuild public hashes and receipts as the games proceed.

A common renderer can now use one sampled tag per equality class,
independent masks and fresh commitments. It caches exact packets for
retries. The two ideal public event streams coincide under consistent
renaming. By the triangle inequality the uniform-bit guessing advantage
is at most half the sum of the two hybrids' total bounds, including their
correctness budgets. This is a conditional statement. No concrete bound
for these BLAKE2s uses, for the Grumpkin key agreement or for joint
UltraHonk simulation follows from the compilation or experiments.
The prototype has no independent cryptographic audit. General UC
realization, active corruption and network anonymity are outside this result.

The [experiment guide](../benchmarks/private-log/README.md) separates
structural checks on real transactions from the assumptions in this argument.
