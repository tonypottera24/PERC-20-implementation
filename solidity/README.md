# PERC-20 operation adapter

`PERC20OperationAdapter.sol` connects the combined TriCipher proof to
executable encrypted state transitions. It implements the two-party semantics
described by the current paper; it is not advertised as a drop-in ERC-20.

## Public-input mapping

| Indices | Meaning |
|---:|---|
| 0 | Chain ID |
| 1 | Verifying operation-contract address |
| 2 | Operation tag: transfer = 1, approve = 2, transferFrom = 3 |
| 3 | Transaction caller (`msg.sender`) |
| 4 | Operation counterparty |
| 5 | Current per-caller nonce |
| 6--7 | Key 1 |
| 8--9 | Key 2 |
| 10--13 | Amount ciphertext under key 1 |
| 14--17 | Same amount ciphertext under key 2 |
| 18--21 | Encrypted bound under key 1 |
| 22 | Balance snapshot ID for transfer or approve, zero for transferFrom |

The adapter checks all context, nonce, key, and current-state fields before
calling the generated UltraHonk verifier. A successful state transition then
increments the caller nonce in the same transaction.

## Operation roles and transitions

| Operation | Caller / key 1 | Counterparty / key 2 | Bound | State transition |
|---|---|---|---|---|
| `transfer(receiver)` | sender | receiver | Active sender balance history | Subtract sender view; add receiver view |
| `approve(receiver)` | owner | allowance receiver | Active owner balance history | Restore previous owner allowance view; debit and store new dual views |
| `transferFrom(owner)` | allowance receiver | owner | Exact current receiver allowance view | Subtract both allowance views; credit caller balance |

`transferFrom` deliberately credits `msg.sender`. Supporting the standard
ERC-20 third-party `to` parameter would require an additional receiver key and
ciphertext relation that the current two-key TriCipher circuit does not prove.

Balances use additive exponential-ElGamal ciphertext arithmetic on Grumpkin.
The Solidity library checks the curve equation `y^2 = x^3 - 17` over Noir's
native BN254 scalar field and uses `(0, 0)` as the identity encoding.

## Anti-lock and replay behavior

The constructor fixes the history capacity. Positive capacities retain the
newest live snapshot IDs in a circular mapping keyed by `id % capacity`.
Capacity zero selects a separate unbounded ID-indexed control. Capacity one
implements latest-only admission. The initial ID is zero. Every incoming
transfer advances the receiver's ID, including zero-valued transfers; caller
operations consume a nonce and reset their caller's history at its final
balance. A self-transfer writes just one snapshot. A reset uses a new ID
and moves the epoch boundary before any subsequent calls can execute.

`snapshotRange(account)` returns the live inclusive bounds.
`isHistoricalBalance(account, id, ciphertext)` checks the ID and commitment.
To construct a proof, read the balance, live range, and account nonce at the
same block. Snapshot IDs are authenticated in the verifier's public input
list. A proof for an expired ID cannot be relabeled even if the ciphertext
bytes are later identical. The 23-input layout requires regenerating the
circuit, verifier, and fixtures together.

## Reproduce

```bash
./scripts/generate_operation_fixtures.sh
./scripts/test_operations.sh
./scripts/benchmark_operations.sh
bash scripts/benchmark_window.sh
```

Tests use real UltraHonk proofs for all three success paths and reject replay,
stale bounds, tampered proofs, and cross-operation/sender/deployment reuse.
The capacity-four tests use real credits to verify the three-credit survival
boundary and four-credit expiry, including identical ciphertext recurrence.

## Remaining scope

The adapter does not implement supply creation proofs, token metadata, a DLP
proof during registration, or a standard third-party
`transferFrom(..., to, ...)` role. Registration starts from encrypted zero;
the first successful outgoing TriCipher proof establishes secret-key
possession. The constructor supports atomic genesis initialization, while the
separate bootstrap entry point exists for the fixed-address test harness.

## Holder-merged inbox benchmark

`PERC20InboxBaseline.sol` is a transfer-only comparison on the same EVM.
It verifies the same TriCipher statement, keeps incoming funds in a second
ciphertext, and authenticates the current spending version. The holder
activates credits with `mergeInbox()`, which advances that version. The
baseline exercises the split-balance policy described in XLS-0096 using
the PERC-20 verifier and EVM environment.

## Private recipient experiment

The PERC20PrivateRecipientAdapter adds a transfer path with four publicly
listed candidate accounts. The sender remains public and pays for the
transaction. The Noir circuit verifies a positive debit, proves that one
candidate receives exactly that amount, and constrains the other three
credits to independently randomized encryptions of zero. Each accepted
call updates all four account balances and appends one snapshot per
candidate. The payment uses the existing spendable balance and the
recipient can prove a subsequent spend immediately.

The adapter checks the canonical candidate order and registered keys,
rejects the sender as a candidate, and rejects duplicate encryption
keys within the transaction. It authenticates the sender's current
nonce and the referenced balance snapshot before using the independent
UltraHonk verifier for this circuit. The regular proof verifier remains
available for the inherited transfer and allowance paths.

The test runner compiles both verifiers and generates real proofs.

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/test_private_recipient.py

The fixtures exercise two recipient choices from the same starting
state. They compare event contents, storage write locations, and input
length. They also open the test ciphertexts with the test account keys
and spend from the selected recipient in the next call. The fixtures
publish synthetic keys and deterministic randomness for verification.
An honest wallet must use fresh, independently sampled nonzero
encryption randomness for every ciphertext.

The privacy claim concerns a public observer comparing two honestly
generated transfers in the same starting state, with the same sender,
amount and candidate set. It compares candidate keys that the observer
cannot decrypt. Under ElGamal message confidentiality and zero
knowledge for the proof transcript, the two possible credit allocations
are indistinguishable. The contract derives the resulting ciphertexts,
gas trace, and public state from those same public inputs, and it
writes every listed account's snapshot metadata regardless of the
allocation. This argument assumes the cryptographic properties of the
underlying schemes. The Lean account model establishes equality of
snapshot metadata across recipient choices.

Candidate-set selection, prior balances, subsequent spends and knowledge
of candidate secret keys affect what an observer can infer outside
that comparison. Every cover update advances the candidate's snapshot
counter. Repeated cover updates can therefore expire an existing proof
even when its owner's plaintext balance remains constant.

## Hidden payer and recipient

`PERC20PrivatePool(verifier, m)` uses the verifier for exactly m members,
where m is 4, 8 or 16. Build the matching circuit from `noir/private_transfer`
with the script in the root README. The deployer fixes the verifier and
group size and calls `initialize(bytes32[])` once. The four-member wrapper
`PERC20PrivateTransfer(verifier)` retains the fixed-array initialization ABI.
The dynamic storage layout requires a new deployment.

The initializer supplies distinct public keys and encrypted balances.
Genesis counters must be identity ciphertexts. Correct encrypted balances,
key ownership, independent key generation and an aggregate supply of at
most 2^64 - 1 are trusted genesis assumptions. The ledger is isolated from
the allowance and recipient-only interfaces.

A relay calls `settle(anchor, proof, inputs)` with 3 + 18m public field
words. Indices are inclusive and each ciphertext is (Rx, Ry, Sx, Sy).

| Indices | Meaning |
|---|---|
| 0–1 | Chain ID and contract address |
| 2 through 1 + 2m | Immutable public keys in initialization order |
| 2 + 2m through 1 + 10m | Historical balance and outgoing-version ciphertexts per key |
| 2 + 10m | Nonzero one-use tag |
| 3 + 10m through 2 + 18m | Encrypted balance and version changes per key |

Genesis uses anchor 0. The live array holds 10m words plus its length.
Each acceptance adds a permanent `checkpoint[tag]` equal to Keccak-256
of the 10m post-state words. The contract checks the anchor against the
proof's reference and adds the verified changes to the live ciphertexts.
A wallet needs the historical ciphertexts and keys to reconstruct the
reference. Retaining the digest costs one word per payment. Removing a
spent record breaks replay protection.

The tag is the first 31 bytes of BLAKE2s-256 over the 16 ASCII bytes
`PERC20-SPEND-v01` followed by big-endian chain ID (8 bytes), contract
address (20), canonical secret scalar (32), and outgoing version (8).
The receiver, amount and checkpoint do not enter the tag. A new proof
at a different snapshot of the same outgoing version cannot consume a
second payment. Each payment increments the payer's encrypted version.
At the maximum uint64 version this key must stop spending. The contract
also rejects zero tags, zero digests and noncanonical outputs.

The manuscript allows a relay to see the keys and changes of a static
set of receive-only accounts, including changes in undelivered packets.
Other keys, private wallet coins and network origins stay hidden. The relay can schedule, delay, omit and repeat issued packets
after observing the public transcript. The ideal interface discloses
packet and reference handles, timing, decisions and equality of tags.
It excludes adaptive key disclosures and active malicious provers. The conditional argument assumes fresh independent randomness,
adaptive multi-user encryption privacy, joint tag pseudorandomness given
the public keys and genesis, and multi-theorem proof simulation on the
modified inputs. Scalar checks alone cannot enforce independence.
The deterministic tests check behavior only.

Membership, relay, tag and digest are visible. Each successful payment
writes the same 8m account words plus a tag-dependent mapping entry.
Competing submissions for one version are linkable. Members can open
their own changes. Network origin, reference choice, timing and external
account information can narrow the roles. The isolated ledger has no
deposits, withdrawals, allowances or membership changes.

## Overlapping sets

PERC20Overlap uses the same public proof layout in increasing registry
order for a selected subset. At start the trusted initializer supplies
a power-of-two registry size and a verifier per supported width. Each
append provides ten words per account, two key coordinates followed by
eight ciphertext words. The contract rejects repeated keys. Seal builds
the complete tree only after every row is loaded. This fixes enrollment.

The caller supplies an anchor, distinct increasing indices, a SHA-256
multiproof, the transfer proof and its public inputs. Each leaf hashes
ten consecutive big-endian words. Interior nodes hash their two child
digests in order. At each level read one sibling for each unpaired
selected node from left to right. Pair adjacent selected siblings directly.
All hashes in the supplied path must be consumed. A single checkpoint
map records the genesis root under zero and every later root under its
tag. The tag excludes both subset and width. Settlement adds changes
to the current selected rows and updates each affected parent once from
live children. Historical blocks or a local archive are required to
construct old paths. The archive is outside the implementation.

With preallocation, the contract toggles bit 255 on the four counter
words for storage. Canonical coordinates have this bit clear. The live
getter, hashing and group arithmetic use the original coordinates.
The same packets can be replayed with the bit mask set to zero on a
separate test chain to measure the cost moved to initialization.

Disclosing two alternatives for one outgoing version can reveal the
payer from the intersection of the public sets. Retrying the same
packet avoids adding a second set for that version. Even one set can
reveal information through selection, reference, timing or passive
members' receipts. The contract does not enforce a set-selection policy.
