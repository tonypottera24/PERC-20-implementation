import Perc20.AntiLock

namespace Perc20

/-- All public candidates receive an encrypted update. In the plaintext model
only the selected candidate receives a positive amount. -/
def creditCandidates (accounts : Fin n → AccountState) (recipient : Fin n)
    (amount : Nat) (candidate : Fin n) : AccountState :=
  (accounts candidate).credit (if candidate = recipient then amount else 0)

theorem recipient_balance_increases (accounts : Fin n → AccountState)
    (recipient : Fin n) (amount : Nat) :
    (creditCandidates accounts recipient amount recipient).balance =
      (accounts recipient).balance + amount := by
  simp [creditCandidates, AccountState.credit]

theorem cover_balance_is_unchanged (accounts : Fin n → AccountState)
    {recipient candidate : Fin n} (amount : Nat) (cover : candidate ≠ recipient) :
    (creditCandidates accounts recipient amount candidate).balance =
      (accounts candidate).balance := by
  simp [creditCandidates, AccountState.credit, cover]

/-- The model exposes the candidate's nonce, latest snapshot identifier and
history length. Ciphertext values are outside this projection. -/
def candidateMetadata (state : AccountState) : Nat × Nat × Nat :=
  (state.nonce, state.latestSnapshotId, state.history.length)

theorem candidate_metadata_independent_of_recipient (accounts : Fin n → AccountState)
    (left right : Fin n) (amount : Nat) :
    (fun i => candidateMetadata (creditCandidates accounts left amount i)) =
      (fun i => candidateMetadata (creditCandidates accounts right amount i)) := by
  funext i
  simp [candidateMetadata, creditCandidates, AccountState.credit, snapshotWindow]

/-- Cover updates alone consume the bounded history budget. -/
theorem cover_updates_can_expire_statement {state : AccountState} {statement : TransferStatement}
    (count : Nat) (bounded : state.history.length ≤ state.capacity)
    (latest : statement.snapshotId = state.latestSnapshotId) (expired : state.capacity ≤ count) :
    (state.creditMany (List.replicate count 0)).transfer statement = none :=
  AccountState.latest_statement_rejected_after_window (List.replicate count 0) bounded latest
    (by simpa using expired)

end Perc20
