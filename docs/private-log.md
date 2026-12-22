# Account transfers without a public selection

Alice can issue one packet to Bob and a competing packet to any other
registered account. Both have the same outgoing tag. The chain receives
the registry root, reference and segment information, two blinded boundary
values per segment, six output words and the proofs. It never receives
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

For a reference height h and stride w the issuer sends max(1,ceil(h/w))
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

The contract does not stop at w payments. Proof generation scans the
whole selected prefix, with two directory paths per segment. The proof
count, verifier cost and calldata grow with history. A sufficiently long
prefix may no longer fit a transaction. This can prevent spending recent
credits. There is no implemented recursive compression, pruning or public
state recovery mechanism. Old data must remain available for replay.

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
2. Replace each blinded link by a hiding commitment to fixed data. Reuse
   the very same value on the two sides of a boundary. No link is reused
   for different issuances.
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
