import Perc20.State

namespace Perc20.AccountState

private theorem creditMany_metadata (state : AccountState) (amounts : List Nat) :
    let after := state.creditMany amounts
    after.capacity = state.capacity ∧ after.nonce = state.nonce ∧
    after.latestSnapshotId = state.latestSnapshotId + amounts.length ∧
    state.balance ≤ after.balance := by
  induction amounts generalizing state with
  | nil => simp [creditMany]
  | cons amount rest ih =>
    obtain ⟨capacity, nonce, snapshotId, balance⟩ := ih (state.credit amount)
    simp only [creditMany, List.length_cons]
    refine ⟨capacity, nonce, ?_, Nat.le_trans (Nat.le_add_right _ _) balance⟩
    rw [snapshotId]
    change state.latestSnapshotId + 1 + rest.length = state.latestSnapshotId + (rest.length + 1)
    omega

/-- Incoming credits leave the nonce unchanged. -/
theorem creditMany_nonce (state : AccountState) (amounts : List Nat) :
    (state.creditMany amounts).nonce = state.nonce :=
  (creditMany_metadata state amounts).2.1

private theorem credit_history_at (state : AccountState) (amount index : Nat)
    (inside : index + 1 < state.capacity) :
    (state.credit amount).history[index + 1]? = state.history[index]? := by
  simp [credit, snapshotWindow, inside]

private theorem creditMany_history_at (state : AccountState) (amounts : List Nat) (index : Nat)
    (inside : index + amounts.length < state.capacity) :
    (state.creditMany amounts).history[index + amounts.length]? = state.history[index]? := by
  induction amounts generalizing state index with
  | nil => simp [creditMany]
  | cons amount rest ih =>
    simp only [List.length_cons] at inside ⊢
    have shifted : index + (rest.length + 1) = (index + 1) + rest.length := by omega
    rw [shifted]
    have insideRest : (index + 1) + rest.length < (state.credit amount).capacity := by
      change (index + 1) + rest.length < state.capacity
      omega
    change ((state.credit amount).creditMany rest).history[(index + 1) + rest.length]? = _
    rw [ih (state.credit amount) (index + 1) insideRest]
    exact credit_history_at state amount index (by omega)

private theorem creditMany_history_length_le (state : AccountState) (amounts : List Nat)
    (bounded : state.history.length ≤ state.capacity) :
    (state.creditMany amounts).history.length ≤ (state.creditMany amounts).capacity := by
  induction amounts generalizing state with
  | nil => exact bounded
  | cons amount rest ih =>
    apply ih (state.credit amount)
    exact snapshotWindow_length_le state.capacity ((state.balance + amount) :: state.history)

private theorem snapshotBalance_afterCredits (state : AccountState) (amounts : List Nat) :
    (state.creditMany amounts).snapshotBalance state.latestSnapshotId =
      (state.creditMany amounts).history[amounts.length]? := by
  have snapshotId := (creditMany_metadata state amounts).2.2.1
  simp [snapshotBalance, snapshotId, Nat.le_add_right]

/-- With fewer than `capacity` credits, a statement for the original newest
snapshot is still accepted. Credit steps preserve its nonce and never reduce
the balance. -/
theorem latest_statement_survives_credits {state : AccountState} {statement : TransferStatement}
    (amounts : List Nat) (accepted : state.accepts statement)
    (latest : statement.snapshotId = state.latestSnapshotId)
    (inside : amounts.length < state.capacity) :
    (state.creditMany amounts).accepts statement := by
  obtain ⟨matchingNonce, matchingSnapshot, withinSnapshot, withinBalance⟩ := accepted
  obtain ⟨_, nonce, _, balance⟩ := creditMany_metadata state amounts
  refine ⟨matchingNonce.trans nonce.symm, ?_, withinSnapshot, Nat.le_trans withinBalance balance⟩
  have original : state.history[0]? = some statement.snapshotBalance := by
    simpa [snapshotBalance, latest] using matchingSnapshot
  have shifted : (state.creditMany amounts).history[amounts.length]? = state.history[0]? := by
    simpa using creditMany_history_at state amounts 0 (by simpa using inside)
  rw [latest, snapshotBalance_afterCredits, shifted, original]

/-- After at least `capacity` credits, the original newest snapshot has been
evicted and a transfer referring to it is rejected. -/
theorem latest_statement_rejected_after_window {state : AccountState} {statement : TransferStatement}
    (amounts : List Nat) (bounded : state.history.length ≤ state.capacity)
    (latest : statement.snapshotId = state.latestSnapshotId)
    (expired : state.capacity ≤ amounts.length) :
    (state.creditMany amounts).transfer statement = none := by
  have capacity := (creditMany_metadata state amounts).1
  have retained := creditMany_history_length_le state amounts bounded
  have evicted : (state.creditMany amounts).history[amounts.length]? = none := by
    apply List.getElem?_eq_none
    omega
  have rejects : ¬ (state.creditMany amounts).accepts statement := by
    intro accepted
    have matchingSnapshot := accepted.2.1
    rw [latest, snapshotBalance_afterCredits, evicted] at matchingSnapshot
    contradiction
  simp [transfer, rejects]

end Perc20.AccountState
