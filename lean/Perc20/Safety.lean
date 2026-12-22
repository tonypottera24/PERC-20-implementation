import Perc20.State

namespace Perc20.AccountState

private theorem accepted_of_transfer {state after : AccountState} {statement : TransferStatement}
    (success : state.transfer statement = some after) : state.accepts statement := by
  by_cases accepted : state.accepts statement
  · exact accepted
  · simp [transfer, accepted] at success

/-- An accepted transfer consumes exactly one nonce. -/
theorem transfer_advances_nonce {state after : AccountState} {statement : TransferStatement}
    (success : state.transfer statement = some after) : after.nonce = state.nonce + 1 := by
  have accepted := accepted_of_transfer success
  rw [transfer, ite_eq_left accepted] at success
  rw [← Option.some.inj success]

/-- A statement cannot be replayed in any later state whose nonce has not decreased. -/
theorem transfer_cannot_replay {state after later : AccountState} {statement : TransferStatement}
    (success : state.transfer statement = some after) (monotoneNonce : after.nonce ≤ later.nonce) :
    later.transfer statement = none := by
  have previousNonce := (accepted_of_transfer success).1
  have nextNonce := transfer_advances_nonce success
  have rejects : ¬ later.accepts statement := by
    intro replay
    have replayNonce := replay.1
    omega
  simp [transfer, rejects]

/-- Every retained balance is at most the current balance. -/
def HistoryBounded (state : AccountState) : Prop :=
  ∀ bound ∈ state.history, bound ≤ state.balance

theorem initial_history_bounded (capacity balance : Nat) : (initial capacity balance).HistoryBounded := by
  intro bound member
  have onSingleton := List.mem_of_mem_take member
  apply Nat.le_of_eq
  simpa [initial] using onSingleton

theorem credit_history_bounded {state : AccountState} (bounded : state.HistoryBounded) (amount : Nat) :
    (state.credit amount).HistoryBounded := by
  intro bound member
  have onNewHistory := List.mem_of_mem_take member
  rcases List.mem_cons.mp onNewHistory with new | old
  · exact Nat.le_of_eq new
  · exact Nat.le_trans (bounded bound old) (Nat.le_add_right _ _)

/-- Resetting to the post-operation balance establishes the invariant for that balance.
The caller uses the same reset shape for transfers, approvals and allowance withdrawals. -/
theorem reset_history_bounded (state : AccountState) (balance : Nat) :
    ({ state with
      balance := balance
      history := snapshotWindow state.capacity [balance] } : AccountState).HistoryBounded := by
  intro bound member
  have onSingleton := List.mem_of_mem_take member
  apply Nat.le_of_eq
  simpa using onSingleton

theorem transfer_history_bounded {state after : AccountState} {statement : TransferStatement}
    (success : state.transfer statement = some after) : after.HistoryBounded := by
  have accepted := accepted_of_transfer success
  rw [transfer, ite_eq_left accepted] at success
  rw [← Option.some.inj success]
  exact reset_history_bounded _ _

/-- On states satisfying the invariant, the historical opening and the proof's
amount check already imply the reference model's current-balance guard. -/
theorem accepts_of_historical_bound {state : AccountState} {statement : TransferStatement}
    (bounded : state.HistoryBounded) (nonce : statement.nonce = state.nonce)
    (lookup : state.snapshotBalance statement.snapshotId = some statement.snapshotBalance)
    (range : statement.amount ≤ statement.snapshotBalance) : state.accepts statement := by
  have member : statement.snapshotBalance ∈ state.history := by
    unfold snapshotBalance at lookup
    split at lookup
    · exact List.mem_of_getElem? lookup
    · contradiction
  exact ⟨nonce, lookup, range, Nat.le_trans range (bounded _ member)⟩

end Perc20.AccountState
