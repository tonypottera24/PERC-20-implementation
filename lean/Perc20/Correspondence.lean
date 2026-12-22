import Perc20.Ring
import Perc20.Safety

namespace Perc20.AccountState

/-- The ring represents the list state for every identifier, including
out-of-range queries. The length equality records the number of live IDs. -/
structure RingRefines (state : AccountState) (epochStart : Nat) (slots : Nat → Nat) : Prop where
  positive : 0 < state.capacity
  ordered : epochStart ≤ state.latestSnapshotId
  length_eq : state.history.length = min state.capacity (state.latestSnapshotId + 1 - epochStart)
  lookup_eq : ∀ id,
    ringLookup slots state.capacity epochStart state.latestSnapshotId id = state.snapshotBalance id

private theorem range_iff_index {capacity epochStart latest id : Nat} (prior : id ≤ latest) :
    firstLive capacity epochStart latest ≤ id ↔ latest - id < min capacity (latest + 1 - epochStart) := by
  simp only [firstLive, Nat.max_le, Nat.lt_min]
  omega

private theorem single_snapshot (state : AccountState) (slots : Nat → Nat)
    (positive : 0 < state.capacity)
    (single : state.history = snapshotWindow state.capacity [state.balance]) :
    state.RingRefines state.latestSnapshotId
      (ringWrite slots state.capacity state.latestSnapshotId state.balance) := by
  refine ⟨positive, Nat.le_refl _, ?_, ?_⟩
  · simp [single, snapshotWindow]
  · intro id
    by_cases newest : id = state.latestSnapshotId
    · subst id
      have live : firstLive state.capacity state.latestSnapshotId state.latestSnapshotId ≤
          state.latestSnapshotId := by
        simp only [firstLive, Nat.max_le]
        omega
      have head : (snapshotWindow state.capacity [state.balance])[0]? = some state.balance := by
        rw [snapshotWindow, List.getElem?_take_of_lt positive]
        rfl
      simpa [ringLookup, ringWrite, snapshotBalance, single, live] using head.symm
    · by_cases past : id ≤ state.latestSnapshotId
      · have earlier : id < state.latestSnapshotId := by omega
        rw [ring_lookup_rejects_before_reset _ earlier]
        simp only [snapshotBalance, past, ite_true]
        symm
        apply List.getElem?_eq_none
        have len : state.history.length ≤ 1 := by
          simpa [single, snapshotWindow] using Nat.min_le_right state.capacity 1
        omega
      · simp [ringLookup, snapshotBalance, past]

/-- Establishes the representation for registration. -/
theorem initial_ring_refines (capacity balance : Nat) (slots : Nat → Nat)
    (positive : 0 < capacity) :
    (initial capacity balance).RingRefines 0 (ringWrite slots capacity 0 balance) :=
  single_snapshot (initial capacity balance) slots positive rfl

/-- A successful abstract debit writes a new slot and starts a new interval. -/
theorem transfer_ring_refines {state after : AccountState} {statement : TransferStatement}
    {epochStart : Nat} {slots : Nat → Nat} (refines : state.RingRefines epochStart slots)
    (success : state.transfer statement = some after) :
    after.RingRefines (state.latestSnapshotId + 1)
      (ringWrite slots state.capacity (state.latestSnapshotId + 1) after.balance) := by
  by_cases accepted : state.accepts statement
  · rw [transfer, ite_eq_left accepted] at success
    rw [← Option.some.inj success]
    exact single_snapshot _ slots refines.positive rfl
  · simp [transfer, accepted] at success

/-- Every query agrees after a credit. This includes older live IDs, the
new head, expired IDs, and IDs that have not been written yet. -/
theorem credit_ring_refines {state : AccountState} {epochStart : Nat} {slots : Nat → Nat}
    (refines : state.RingRefines epochStart slots) (amount : Nat) :
    (state.credit amount).RingRefines epochStart
      (ringWrite slots state.capacity (state.latestSnapshotId + 1) (state.balance + amount)) := by
  have ordered : epochStart ≤ state.latestSnapshotId := refines.ordered
  have within : epochStart ≤ state.latestSnapshotId + 1 := by omega
  have length_eq :
      (state.credit amount).history.length =
        min state.capacity (state.latestSnapshotId + 1 + 1 - epochStart) := by
    simp only [credit, snapshotWindow, List.length_take, List.length_cons, refines.length_eq]
    omega
  refine ⟨refines.positive, within, length_eq, ?_⟩
  intro id
  change ringLookup _ state.capacity epochStart (state.latestSnapshotId + 1) id =
    (state.credit amount).snapshotBalance id
  by_cases reached : id ≤ state.latestSnapshotId + 1
  · by_cases live : firstLive state.capacity epochStart (state.latestSnapshotId + 1) ≤ id
    · by_cases newest : id = state.latestSnapshotId + 1
      · subst id
        rw [ring_lookup_after_append_new _ _ refines.positive within]
        have head :
            (snapshotWindow state.capacity ((state.balance + amount) :: state.history))[0]? =
              some (state.balance + amount) := by
          rw [snapshotWindow, List.getElem?_take_of_lt refines.positive]
          rfl
        simpa [credit, snapshotBalance] using head.symm
      · have older : id ≤ state.latestSnapshotId := by omega
        have advancedAge : state.latestSnapshotId + 1 - id = state.latestSnapshotId - id + 1 := by omega
        have newIndex := (range_iff_index reached).mp live
        have fits : state.latestSnapshotId + 1 - id < state.capacity :=
          Nat.lt_of_lt_of_le newIndex (Nat.min_le_left _ _)
        rw [ring_lookup_after_append_old _ _ live older, refines.lookup_eq]
        simp only [snapshotBalance, credit, reached, older, ite_true, snapshotWindow]
        rw [List.getElem?_take_of_lt fits, advancedAge, List.getElem?_cons_succ]
    · simp only [ringLookup, live, false_and, ite_false]
      unfold snapshotBalance
      change none = (if id ≤ state.latestSnapshotId + 1 then
        (state.credit amount).history[state.latestSnapshotId + 1 - id]? else none)
      rw [ite_eq_left reached]
      symm
      apply List.getElem?_eq_none
      rw [length_eq]
      have outside := mt (range_iff_index reached).mpr live
      exact Nat.le_of_not_gt outside
  · simp [ringLookup, snapshotBalance, credit, reached]

/-- Replay a sequence of credits against the storage implementation. -/
def creditSlots (state : AccountState) (slots : Nat → Nat) : List Nat → Nat → Nat
  | [] => slots
  | amount :: rest => creditSlots (state.credit amount)
      (ringWrite slots state.capacity (state.latestSnapshotId + 1) (state.balance + amount)) rest

theorem creditMany_ring_refines {state : AccountState} {epochStart : Nat} {slots : Nat → Nat}
    (refines : state.RingRefines epochStart slots) (amounts : List Nat) :
    (state.creditMany amounts).RingRefines epochStart (creditSlots state slots amounts) := by
  induction amounts generalizing state slots with
  | nil => exact refines
  | cons amount rest ih => exact ih (credit_ring_refines refines amount)

end Perc20.AccountState
