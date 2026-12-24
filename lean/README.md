# PERC-20 formal model

Run `lake build` here using the toolchain selected by `lean-toolchain`.
The project uses Lean's bundled libraries.

| Module | Properties |
|---|---|
| `State.lean` | Account state, optional lookup by ID, credit, and authenticated transfer |
| `AntiLock.lean` | The newest admissible statement survives fewer than `capacity` credits and expires at or beyond that boundary |
| `Safety.lean` | Nonce advancement and replay rejection, and the historical-balance invariant that implies the explicit current-balance guard |
| `Accounting.lean` | Conservation across local transfers, approval replacement, and allowance withdrawal |
| `Ring.lean` | Modulo-slot uniqueness for live IDs and reset rejection, plus the subtraction-first lower bound |
| `Correspondence.lean` | Agreement between the account list and ring for every query after initialization, credits, and successful transfer resets |

The verified scope is a positive-capacity account model over natural numbers
and a mathematical slot map. The proof assumes authenticated statement data.
It abstracts over ciphertexts, finite counters, the proof verifier, Solidity
storage encoding, and EVM execution. The Solidity integration suite exercises
the interface and real proofs at concrete points. The unbounded on-chain
measurement control is separate from the positive-capacity refinement.

For a dependency check on a theorem, put its full name after `#print axioms`
in a Lean file with `import Perc20` and run it with `lake env lean`.

## Hidden roles

`PrivateRecipient.lean` checks candidate metadata equality for the
public-payer extension and shows that cover updates alone can exhaust a
bounded history.

`PrivateTransfer.lean` uses a transfer model for any finite group with
ideal tags (payer, outgoing version). It assumes authentic snapshots and
a deterministic collision-free representation of tag equality. It does
not model the ability to derive the payer from a tag. In particular:

- `funded` derives current solvency from the historical check.
- `reachable_safe` proves the invariant and total supply at all reachable states.
- `survives_others` covers every finite trace paid by others.
- `different_payers_commute` proves both orders of two initially eligible
  different-payer payments work and yield identical live balances and
  versions. Intermediate checkpoint sets can differ.
- `excludes_competing_spend` rules out any later use of the same version.
- `distinct_accepted_tags` proves successful traces have no duplicate tags.
- `next_payment` lets either endpoint spend an affordable positive amount
  from the successor snapshot.
- `balance_fits` bounds every reachable balance by the 64-bit range when
  the initial aggregate supply fits that range.

`PrivateRefinement.lean` adds the range checks for the historical balance
and outgoing version. Its specification checks the current counter and
funds directly. Both sides assume authenticated inputs. For any finite
request list from a valid state, `trace_refines` gives identical accept
and reject decisions, final balances, counters and snapshot sets.
`decisions_simulated` and `equal_decisions` show that a precheck bit and
a consistently assigned injective label per payer-version pair suffice
to reproduce the decisions. Failed prechecks never consume a label.
For histories from genesis where all reference checks pass,
`prepared_decisions` derives equal decisions from equal sequences of
renamed tags alone, including repeated submissions.

The model abstracts proof verification, tag generation and encryption.
Computational anonymity, network behavior, EVM bytecode and a complete
UC realization remain outside the Lean development.

## Preparing and scheduling packets

`PrivateSchedule.lean` defines immutable packet handles. A finite decision
tree can prepare a payment, send any handle or stop. The next command can
depend on the last success bit. Issuing a packet checks historical funds
and ranges once. The queue retains packets even after successful delivery.
`Schedule.retained` shows that settlement preserves each stored reference.
`Schedule.scheduled_refines` and `Schedule.from_genesis` prove that a tag
test and a live version and funds test give identical decisions, final
projected states and queues for all such trees. The plaintext state and
queue are internal objects in this comparison. The online simulation of
cryptographic transcripts in the paper is a separate conditional argument.

## Overlapping selections

PrivateOverlap.lean uses an injective mapping from the local positions in
each request to immutable registry indices. The width and mapping can change
between requests. The selected and outside lemmas describe the effect of
applying the local changes to the live registry. The guard and ideal_guard
lemmas transport local authorization to the spent-tag rule and the live
specification. Conflict and survival therefore hold across widths. The
schedule theorem applies the existing decision-tree result after lifting
each request. The singleton_intersection lemma identifies the common
payer when two equal ideal tags have only one shared candidate. This
leakage fact applies even before settlement. The decode_word identity checks
the reversible XOR encoding, independently of contract code. The model
assumes authenticated projections and abstracts from Merkle verification.

## Pending wallet releases

PrivateWallet.lean models one writer domain with a durable outgoing
version and an optional ordered list. History records emissions as ghost
state. Pause, restart and private refusals produce no emission. The
retained and one_list lemmas imply that the intersection of all lists
sharing a tag equals the initial list. The pending and rotate lemmas
connect the guard to the spent records of a valid, finalized ledger.
Availability of the winning receipt and a single durable state are
external premises.

The positive payment predicate and scheduling proofs are unchanged.
Eligible factors out the common checks for the separate verifier that
also permits zero. The cancel theorem proves preservation of all
balances and advancement of the payer counter. Mixed traces conserve
supply and a competing use of the tag cannot succeed after either
kind of settlement. These proofs abstract from SQLite, consensus,
the byte encoding of proofs and computational privacy.

## Adaptive relay and conditional bound

PrivateRelay.lean separates a private ledger that checks the live version
and funds from a public machine with cached packets and used labels.
An adaptive plan can branch on any public response from a common renderer.
The from_genesis theorem replays the public transcript from issuance
metadata, labels and delivery handles. The theorem includes the zero
amount case. It assumes trusted issuance and abstracts the renderer,
so it does not verify cryptographic indistinguishability.

PrivateTag.lean proves that splicing an independent tag table at distinct
hidden frames leaves adaptive observations unchanged until a public query
hits a frame. The count_bound lemma compares acceptance counts over finite
coupled samples. The probability of such a query and the applicability of
the random oracle model to a particular hash are separate questions.

PrivateHybrid.lean works with rational acceptance probabilities. Given
the individual game bounds, relay_bound proves their sum for q proof
switches and h key switches. The observable_failure corollary covers a
public failure indicator. See the [full argument](../docs/relay-simulation.md)
for the exact hypotheses, order of switches and remaining assumptions.

## Recipient openings

PrivateReceipt.lean gives a nonpayer its prior numerical opening, the
decrypted group elements from an authenticated transition and an optional
amount hint. The local update computes a tentative sum and checks four
group elements. It needs only forward encoding. The model assumes correct
decryption and an encoding injective on the unsigned 64-bit range.

* Receipt.update_iff shows that a bounded successor is accepted exactly
  with the true previous opening, correct hint and correct result. This
  covers a zero credit for a selected cover account.
* Receipt.synchronized composes the check across any finite sequence of
  successful payments by others with all notices delivered. Unselected
  accounts can skip identity changes by Overlap.outside.
* Receipt.forward connects a recipient's new witness to Refinement.allow
  for any positive affordable payment to a distinct account. It requires
  a reachable ledger, bounded supply and space for a counter increment.
* Hybrid.notice_bound adds the assumed multi-user notice bound to the
  existing game calculation. The encryption guarantee is a premise.

These theorems abstract finality, event order, group operations, software,
authenticated keys, notification delivery and availability of public paths.
They do not prove cryptographic security or liveness.

## Adaptive wallet sessions

PrivateSession.lean checks the selected accounts, versions, balances,
reference and cancellation policy at issuance. A successful delivery
stores the new record at the handle plus one. Record zero is genesis.

* Session.agreement compares spent-tag execution to a direct check of
  the live payer version. The two engines produce identical replies,
  including wallet updates, and final archives on finite plans that
  branch on prior replies.
* Session.passive_slot and Session.cancellation_slots specify what a
  known receive-only account sees at issue. Session.active_common
  locates the payer among unexposed common members.
* Session.replay and Session.from_genesis connect public events to
  label replay. Session.same_view requires equal projected histories
  and a common renderer. This deterministic agreement is separate from
  the indistinguishability of real and simulated byte strings.

PrivateSwitches.lean counts the unequal plaintext pairs needed by the
two encryption games. Session.notice_cost and Session.change_cost
give the per-issue counts. Session.budget sums them over all admitted
issues. A cancellation changes only the counter. Fixed recipient
disclosures remove the notice challenge and the recipient account
challenge. The proof does not count all ciphertexts on the wire.

These results assume authenticated history, an honest issuer and
reliable private updates. A wallet that restricts replacements to the
same list applies the separate PrivateWallet rule before release.

## Private log

PrivateLog.lean models a confirmed history as a sequence of funded
transfers and cancellations. With injective tag naming, detects and
exact_scan recover the debit positions, version and balance. The lower,
scan_bound and from_prefix theorems connect partial credit openings and
a fresh historical tag to current funds. concatenate and segmented_bound
require the same cursor and account across segment boundaries. The
invariant includes supply conservation. Finally equal_events and
equal_simulations compare histories that can change both hidden roles
while matching the public schedule, equality pattern and exposed receipts.
These are exact statements about abstract records and a common renderer.
See the [protocol assumptions](../docs/private-log.md).

PrivateRecursive.lean defines the meaning of a prefix certificate after
verification and binding of the account and openings. certified_prefix
proves the exact length and cursor by induction on full blocks. resume
covers a fresh or cached certificate. final_shape places the end in the
next stride. final_bound and final_funded transfer the debit count,
balance bound and funding result to the last block, including a pending
payment with a fresh tag. The model assumes authenticated records and
consistent abstract claims. It does not verify the recursive backend,
proof bytes, compiler, hash functions, or cache implementation.

PrivateIncremental.lean models a wallet containing a certified cursor,
a bounded suffix and a current cursor. The records before the boundary
are ghost data in the specification. The executable feed rule advances
the current cursor with just the new batch. On overflow it also moves
the boundary across one old full block. The proof of feed_preserves
uses the actual take/drop split and the previous certificate. Theorems
synchronized and after_restart cover arbitrary sequences of batches up
to the stride. prefix_position proves that the discarded count is a
multiple of the stride and characterizes the retained length. With a
consistent checkpoint, restored_ledger gives exact funds and outgoing
version for full openings. restored_bound allows missing credits. These
claims require authenticated ledger inputs and consistent credit choices.
They do not cover serialization, key management or cryptographic security.

PrivateLogSession.lean checks a log interface in which a successful
delivery appends the next height regardless of handle order.
PrivateLog.Online.from_genesis covers finite plans branching on public
replies and private ledger updates. The two guards give the same replies,
updates and archive. A public renderer can derive the replies from issue
and delivery events using a label cache. Unknown handles receive a
refusal. An issued zero payment discloses its dummy payee and zero if
the payee is exposed. The theorem assumes an injective naming of
payer versions and a common renderer. A name models an opaque equality
class. PrivateLog.Online.session_gap adds the assumed bounds for the
five experiments. Neither theorem establishes any cryptographic premise.

For any positive stride and any partition into batches up to that
stride, PrivateLog.Stream.total_rotations counts every promotion of a
full block to a checkpoint from genesis. The count after h positive
records is max(0, floor((h−1)/w)−1). At genesis the count is zero.
It excludes proof generation during payment preparation.

PrivateDeferred.lean models a frozen proving window at height a and a
displayed cursor after observing a suffix through h. The suffix is ghost
data. The wallet reacquires the same authenticated records when it
refreshes. In PrivateLog.Deferred, freeze and observe preserve Pending.
displayed equates the observed cursor with full replay and live_view
relates it to the ledger with complete openings. catch_up permits
different replay batches up to the stride and reestablishes the window
invariant, so another observation period can follow. work counts exactly
K(h)−K(a) new certificates, where K is Stream.certifications. This is
independent of batch placement. issue relates the refreshed version to
the historical tag, proves funding with bounded credit claims and
excludes later payments or cancellations using the same tag after the
first settles. The result assumes matching openings, authenticated
replay and a valid live ledger. It does not bound runtime or model I/O.

[PrivateLag.lean](Perc20/PrivateLag.lean) models partial maintenance of
the proving window. For positive width w, a wallet whose proving window
ends at a can track the observed height h with limit L by advancing to
max(a, h−Lw). The certificate offset and the processed height are different.
PrivateLog.Lag.range and split_target show that a prefix of the observed
suffix reaches the chosen target. height_gap gives the remaining read
count. shift and proof_gap give the corresponding count of certificates.
advance shows that a partial replay preserves Pending for the suffix
still to be processed. maintained relates both counts to actual rotations
of Stream.feed and proves that completing replay gives the displayed
cursor. Only persistent proofs enter the count. Queued events beyond
the processed head and waiting time are outside the model.

same_authorization allows different splits and widths under a common
credit rule. With full openings, guard identifies the test on the
recovered cursor with the historical ledger guard. erase removes the
cursor from every attempted request, and same_ledger compares two such
sequences with the same ordered payments. Both decision lists and
final ledgers agree even for zero cancellations, earlier references and
repeated deliveries. The premises include authenticated histories,
injective labels, consistent saved windows and completed replay.
They do not establish the timing, privacy or correctness of the concrete
prover, storage or IO implementation.
