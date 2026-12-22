import Perc20.State

namespace Perc20

/-- The inclusive start of the live interval after eviction. -/
def firstLive (capacity epochStart latest : Nat) : Nat :=
  max epochStart (latest + 1 - capacity)

/-- The subtraction-first calculation used by the finite-width adapter. -/
theorem firstLive_eq_subtraction_first {capacity epochStart latest : Nat}
    (ordered : epochStart ≤ latest) :
    firstLive capacity epochStart latest =
      if capacity ≤ latest - epochStart then latest - capacity + 1 else epochStart := by
  unfold firstLive
  split
  next beyond =>
    have beforeStart : epochStart ≤ latest + 1 - capacity := by omega
    rw [Nat.max_eq_right beforeStart]
    omega
  next inside =>
    have afterStart : latest + 1 - capacity ≤ epochStart := by omega
    exact Nat.max_eq_left afterStart

def ringWrite (slots : Nat → α) (capacity id : Nat) (value : α) : Nat → α :=
  fun slot => if slot = id % capacity then value else slots slot

def ringLookup (slots : Nat → α) (capacity epochStart latest id : Nat) : Option α :=
  if firstLive capacity epochStart latest ≤ id ∧ id ≤ latest then
    some (slots (id % capacity))
  else none

private theorem different_slots {capacity earlier later : Nat}
    (ordered : earlier < later) (close : later < earlier + capacity) :
    earlier % capacity ≠ later % capacity := by
  intro same
  have earlierSplit := Nat.mod_add_div earlier capacity
  have laterSplit := Nat.mod_add_div later capacity
  have orderedQuotient : earlier / capacity ≤ later / capacity :=
    Nat.div_le_div_right (Nat.le_of_lt ordered)
  have strictlyOrdered : earlier / capacity < later / capacity := by
    apply Nat.lt_of_le_of_ne orderedQuotient
    intro equal
    rw [equal, same] at earlierSplit
    omega
  have productOrder :=
    Nat.mul_le_mul_left capacity (Nat.succ_le_of_lt strictlyOrdered)
  rw [Nat.mul_succ] at productOrder
  omega

/-- The new entry is readable immediately with every positive capacity. -/
theorem ring_lookup_after_append_new (slots : Nat → α) (value : α)
    {capacity epochStart latest : Nat} (positive : 0 < capacity) (active : epochStart ≤ latest + 1) :
    ringLookup (ringWrite slots capacity (latest + 1) value) capacity epochStart (latest + 1)
      (latest + 1) = some value := by
  have live : firstLive capacity epochStart (latest + 1) ≤ latest + 1 := by
    simp only [firstLive, Nat.max_le]
    omega
  simp [ringLookup, ringWrite, live]

/-- Every older ID still in the new live interval reads the same physical
value after an append. The overwritten slot cannot alias any surviving ID. -/
theorem ring_lookup_after_append_old (slots : Nat → α) (value : α)
    {capacity epochStart latest id : Nat} (inside : firstLive capacity epochStart (latest + 1) ≤ id)
    (earlier : id ≤ latest) :
    ringLookup (ringWrite slots capacity (latest + 1) value) capacity epochStart (latest + 1) id =
      ringLookup slots capacity epochStart latest id := by
  have insideOld : firstLive capacity epochStart latest ≤ id := by
    simp only [firstLive, Nat.max_le] at inside ⊢
    omega
  have close : latest + 1 < id + capacity := by
    simp only [firstLive, Nat.max_le] at inside
    omega
  have slotsDifferent := different_slots (capacity := capacity) (earlier := id)
    (later := latest + 1) (by omega) close
  have atMostNext : id ≤ latest + 1 := by omega
  simp [ringLookup, ringWrite, inside, earlier, insideOld, atMostNext, slotsDifferent]

/-- Reset invalidates all earlier IDs, even when their physical slots remain. -/
theorem ring_lookup_rejects_before_reset (slots : Nat → α)
    {capacity latest id : Nat} (old : id < latest) :
    ringLookup slots capacity latest latest id = none := by
  have expired : ¬ (firstLive capacity latest latest ≤ id ∧ id ≤ latest) := by
    simp only [firstLive, Nat.max_le]
    omega
  simp [ringLookup, expired]

/-- A live interval uses no more than the configured capacity. -/
theorem ring_live_interval_length_le (capacity epochStart latest : Nat) :
    latest + 1 - firstLive capacity epochStart latest ≤ capacity := by
  have beforeWindow : latest + 1 - capacity ≤ firstLive capacity epochStart latest :=
    Nat.le_max_right _ _
  omega

end Perc20
