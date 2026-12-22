import Perc20.PrivateOverlap

namespace Perc20.PrivateTransfer.Overlap.Wallet

variable {n : Nat} {owner : Member n}

def indices (p : Request n) := (List.finRange p.width).map p.atId
def version (p : Request n) := (tag (lift p)).2

/-- Observable emissions of one wallet. The list of requests is ghost history.
Only the current counter and optional pin have to survive a restart. A pause,
a restart, a private refusal or the passage of time is a stuttering step.
The trusted finality oracle supplies the actual registry for this account. -/
inductive History (owner : Member n) :
    Nat → Option (List (Member n)) → List (Request n) → Prop where
  | start (v) : History owner v none []
  | emit {v pin log} (p : Request n) (past : History owner v pin log)
      (payer : p.atId p.sender = owner) (current : version p = v)
      (allowed : pin = none ∨ pin = some (indices p)) :
      History owner v (some (indices p)) (p :: log)
  | confirm {v ids log} (past : History owner v (some ids) log)
      (s : Ledger n) (valid : Valid s) (used : s.spent owner v) :
      History owner (v+1) none log

variable {v : Nat} {pin : Option (List (Member n))} {log : List (Request n)}

/-- Every earlier emission is from a closed version or matches the current pin. -/
theorem retained (h : History owner v pin log) (p : Request n) (hp : p ∈ log) :
    version p < v ∨ (version p = v ∧ pin = some (indices p)) := by
  induction h with
  | start => simp at hp
  | emit q _ _ current allowed ih =>
    rcases List.mem_cons.mp hp with rfl | old
    · exact Or.inr ⟨current, rfl⟩
    rcases ih old with earlier | ⟨same, stored⟩
    · exact Or.inl earlier
    refine Or.inr ⟨same, ?_⟩
    rcases allowed with empty | pinned
    · simp [empty] at stored
    · exact pinned.symm.trans stored
  | confirm _ _ _ _ ih =>
    rcases ih hp with earlier | same
    · exact Or.inl (Nat.lt_succ_of_lt earlier)
    · exact Or.inl (same.1 ▸ Nat.lt_succ_self _)

private theorem agrees_with_pin (h : History owner v pin log) (p q : Request n)
    (hp : p ∈ log) (current : version p = v)
    (allowed : pin = none ∨ pin = some (indices q)) : indices p = indices q := by
  obtain ⟨_, stored⟩ := (retained h p hp).resolve_left (by omega)
  rcases allowed with empty | pinned
  · simp [empty] at stored
  · exact Option.some.inj (stored.symm.trans pinned)

/-- Covers arbitrary pairs in the log, including unsent-to-chain alternatives. -/
theorem one_list (h : History owner v pin log) (p q : Request n)
    (hp : p ∈ log) (hq : q ∈ log) (same : tag (lift p) = tag (lift q)) :
    indices p = indices q := by
  have eq : version p = version q := congrArg Prod.snd same
  induction h with
  | start => simp at hp
  | emit r past _ current allowed ih =>
    rcases List.mem_cons.mp hp with rfl | oldP <;> rcases List.mem_cons.mp hq with rfl | oldQ
    · rfl
    · exact (agrees_with_pin past q p oldQ (eq.symm.trans current) allowed).symm
    · exact agrees_with_pin past p q oldP (eq.trans current) allowed
    · exact ih oldP oldQ
  | confirm _ _ _ _ ih => exact ih hp hq

theorem intersection (h : History owner v pin log) (p : Request n) (hp : p ∈ log) (i : Member n) :
    (∀ q ∈ log, tag (lift p) = tag (lift q) → i ∈ indices q) ↔ i ∈ indices p := by
  constructor
  · intro all
    exact all p hp rfl
  · intro member q hq same
    rw [← one_list h p q hp hq same]
    exact member

/-- For the optional verifier, any amount of zero is a pure version advance. -/
theorem cancel {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Eligible s p)
    (zero : p.amount = 0) :
    Valid (settle s p) ∧ (settle s p).live.funds = s.live.funds ∧
    (settle s p).live.version p.payer = s.live.version p.payer + 1 ∧
    (settle s p).spent p.payer (p.anchor.version p.payer) := by
  refine ⟨eligible_preserve inv ok, ?_, by simp [settle, advance], Or.inr ⟨rfl, rfl⟩⟩
  funext i
  simp [settle, advance, zero]

/-- A fresh version cannot be confirmed while the live counter is unchanged. -/
theorem pending {s : Ledger n} (inv : Valid s) (same : s.live.version owner = v) :
    ¬s.spent owner v := by
  rw [inv.tags, same]
  exact Nat.lt_irrefl _

/-- The winner may be any authorization for this payer and version. After it
settles the wallet guard accepts any list for the next version. The prover
and registry still enforce affordability, range and reference constraints. -/
theorem rotate {s : Ledger n} {p : Payment n} {ids : List (Member n)}
    (h : History owner v (some ids) log) (inv : Valid s) (ok : Eligible s p)
    (winner : tag p = (owner, v)) (q : Request n)
    (next : tag (lift q) = (owner, v + 1)) :
    History owner (v+1) (some (indices q)) (q :: log) := by
  have used : (settle s p).spent owner v := Or.inr (Prod.mk.inj winner.symm)
  exact .emit q (.confirm h _ (eligible_preserve inv ok) used)
    (congrArg Prod.fst next) (congrArg Prod.snd next) (Or.inl rfl)

/-- Payments and cancellations can be arbitrarily interleaved. -/
inductive Mixed : Ledger n → Ledger n → Prop where
  | refl (s) : Mixed s s
  | step {s t p} : Mixed s t → Eligible t p → Mixed s (settle t p)

theorem mixed_safe {s t : Ledger n} (inv : Valid s) (run : Mixed s t) :
    Valid t ∧ total t.live = total s.live ∧ ∀ i d, s.spent i d → t.spent i d := by
  induction run with
  | refl => exact ⟨inv, rfl, fun _ _ h => h⟩
  | @step t p _ ok ih =>
    obtain ⟨safe, supply, used⟩ := ih
    refine ⟨eligible_preserve safe ok, Eq.trans ?_ supply, fun i d h => Or.inl (used i d h)⟩
    by_cases zero : p.amount = 0
    · unfold total
      rw [(cancel safe ok zero).2.1]
    · exact conserved safe ⟨ok.1, ok.2.1, Nat.pos_of_ne_zero zero, ok.2.2⟩

theorem first_wins {s t : Ledger n} {p q : Payment n}
    (inv : Valid s) (ok : Eligible s p) (later : Mixed (settle s p) t)
    (same : tag q = tag p) : ¬Eligible t q := by
  have used : (settle s p).spent q.payer (q.anchor.version q.payer) :=
    Or.inr (Prod.mk.inj same)
  exact fun h => h.2.2.2 ((mixed_safe (eligible_preserve inv ok) later).2.2 _ _ used)

end Perc20.PrivateTransfer.Overlap.Wallet
