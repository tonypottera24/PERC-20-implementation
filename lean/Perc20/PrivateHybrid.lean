import Std

namespace Perc20.PrivateTransfer.Hybrid

/- Rational acceptance probabilities of a fixed transcript test. This module
checks the arithmetic of the reductions, not cryptographic indistinguishability.
The same calculation applies to a test which detects the public failure flag. -/

def Gap (x y e : Rat) : Prop := x ≤ y + e ∧ y ≤ x + e

theorem Gap.chain {x y z a b : Rat} (left : Gap x y a) (right : Gap y z b) :
    Gap x z (a+b) := by
  constructor
  · have step : y + a ≤ z + b + a := Rat.add_le_add_right.mpr right.1
    rw [Rat.add_assoc, Rat.add_comm b a] at step
    exact Rat.le_trans left.1 step
  · have step : y + b ≤ x + a + b := Rat.add_le_add_right.mpr left.2
    rw [Rat.add_assoc] at step
    exact Rat.le_trans right.2 step

/-- A game may terminate before the designated switch. In that case
adjacent experiments are identical, so the same step bound suffices. -/
theorem prefix_bound (p : Nat → Rat) (n : Nat) (e : Rat)
    (step : ∀ i, i < n → Gap (p i) (p (i+1)) e) : Gap (p 0) (p n) (n * e) := by
  induction n with
  | zero =>
    change Gap (p 0) (p 0) ((0 : Rat) * e)
    simp [Gap, Rat.zero_mul, Rat.add_zero]
  | succ k ih =>
    have prev := ih (fun i h => step i (Nat.lt_succ_of_lt h))
    have both := prev.chain (step k (Nat.lt_succ_self k))
    rw [Rat.natCast_add, Rat.add_mul]
    change Gap _ _ (↑k * e + (1 : Rat) * e)
    rw [Rat.one_mul]
    exact both

/-- proof 0 uses the simulated family setup and real proofs.
The last proof game and the first tag game must be the same experiment.
An encryption game bound covers all unexposed outputs. -/
theorem relay_bound (q h : Nat) (real monitored ideal : Rat)
    (proofs tags : Nat → Rat) (bad setup single key enc : Rat)
    (correct : Gap real monitored bad)
    (family : Gap monitored (proofs 0) setup)
    (proofStep : ∀ j, j < q → Gap (proofs j) (proofs (j+1)) single)
    (link : proofs q = tags 0)
    (tagStep : ∀ i, i < h → Gap (tags i) (tags (i+1)) key)
    (encrypt : Gap (tags h) ideal enc) :
    Gap real ideal (bad + setup + q * single + h * key + enc) := by
  have first := (correct.chain family).chain (prefix_bound proofs q single proofStep)
  rw [link] at first
  exact (first.chain (prefix_bound tags h key tagStep)).chain encrypt

/-- Visible notices add one assumed multi-user encryption bound. Private
    responses are already driven by the ideal ledger at the new switch. -/
theorem notice_bound (q h : Nat) (real monitored hidden ideal : Rat)
    (proofs tags : Nat → Rat) (bad notice setup single key enc : Rat)
    (correct : Gap real monitored bad)
    (boxes : Gap monitored hidden notice)
    (family : Gap hidden (proofs 0) setup)
    (proofStep : ∀ j, j < q → Gap (proofs j) (proofs (j+1)) single)
    (link : proofs q = tags 0)
    (tagStep : ∀ i, i < h → Gap (tags i) (tags (i+1)) key)
    (encrypt : Gap (tags h) ideal enc) :
    Gap real ideal (bad + notice + setup + q * single + h * key + enc) :=
  relay_bound q h real hidden ideal proofs tags (bad + notice) setup single key enc
    (correct.chain boxes) family proofStep link tagStep encrypt

theorem observable_failure {p budget : Rat} (h : Gap 0 p budget) : p ≤ budget := by
  simpa only [Rat.zero_add] using h.2

end Perc20.PrivateTransfer.Hybrid
