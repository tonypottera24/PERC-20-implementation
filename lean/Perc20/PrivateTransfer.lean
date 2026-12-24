import Std

namespace Perc20.PrivateTransfer

/- The public keys are immutable. An authenticated checkpoint corresponds
to a genuine ledger snapshot. The ideal tag is a pair (account, outgoing version)
with equality only, representing collision-free, deterministic nullifiers.
This model makes no computational privacy claim. -/

abbrev Member (n : Nat) := Fin n

variable {n : Nat}

structure Snapshot (n : Nat) where
  funds : Member n → Nat
  version : Member n → Nat

structure Ledger (n : Nat) where
  live : Snapshot n
  known : Snapshot n → Prop
  spent : Member n → Nat → Prop

structure Payment (n : Nat) where
  anchor : Snapshot n
  payer : Member n
  payee : Member n
  amount : Nat

def initial (b : Member n → Nat) : Ledger n :=
  let genesis : Snapshot n := ⟨b, fun _ => 0⟩
  ⟨genesis, fun a => a = genesis, fun _ _ => False⟩

-- There is deliberately no live balance or version comparison in the guard.
def Accepts (s : Ledger n) (p : Payment n) : Prop :=
  s.known p.anchor ∧ p.payer ≠ p.payee ∧ 0 < p.amount ∧
  p.amount ≤ p.anchor.funds p.payer ∧ ¬s.spent p.payer (p.anchor.version p.payer)

def advance (a : Snapshot n) (p : Payment n) : Snapshot n where
  funds i := if i = p.payer then a.funds i - p.amount
             else if i = p.payee then a.funds i + p.amount else a.funds i
  version i := if i = p.payer then a.version i + 1 else a.version i

def settle (s : Ledger n) (p : Payment n) : Ledger n where
  live := advance s.live p
  known a := s.known a ∨ a = advance s.live p
  spent i v := s.spent i v ∨ (i = p.payer ∧ v = p.anchor.version p.payer)

structure Valid (s : Ledger n) : Prop where
  recorded : s.known s.live
  tags : ∀ i v, s.spent i v ↔ v < s.live.version i
  ordered : ∀ a, s.known a → ∀ i, a.version i ≤ s.live.version i ∧
    (a.version i = s.live.version i → a.funds i ≤ s.live.funds i)

theorem initial_valid (b : Member n → Nat) : Valid (initial b) := by
  constructor
  · exact rfl
  · intro i v
    simp [initial]
  · intro a h i
    change a = _ at h
    subst a
    simp [initial]

/-- Common checks for payments and the optional zero-value cancellation. -/
def Eligible (s : Ledger n) (p : Payment n) : Prop :=
  s.known p.anchor ∧ p.payer ≠ p.payee ∧ p.amount ≤ p.anchor.funds p.payer ∧
    ¬s.spent p.payer (p.anchor.version p.payer)

theorem Accepts.eligible {s : Ledger n} {p : Payment n} (ok : Accepts s p) : Eligible s p :=
  ⟨ok.1, ok.2.1, ok.2.2.2⟩

theorem eligible_funded {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Eligible s p) :
    p.anchor.version p.payer = s.live.version p.payer ∧ p.amount ≤ s.live.funds p.payer := by
  obtain ⟨past, bound⟩ := inv.ordered p.anchor ok.1 p.payer
  have fresh := mt (inv.tags p.payer (p.anchor.version p.payer)).mpr ok.2.2.2
  have same := Nat.le_antisymm past (Nat.le_of_not_lt fresh)
  exact ⟨same, Nat.le_trans ok.2.2.1 (bound same)⟩

theorem eligible_preserve {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Eligible s p) :
    Valid (settle s p) := by
  have same := (eligible_funded inv ok).1
  constructor
  · exact Or.inr rfl
  · intro i v
    simp only [settle, advance, inv.tags, same]
    by_cases e : i = p.payer
    · subst i
      simp
      omega
    · simp [e]
  · intro a h i
    rcases h with old | rfl
    · obtain ⟨ordered, monotone⟩ := inv.ordered a old i
      by_cases e : i = p.payer
      · simp only [settle, advance, ite_eq_left e]
        omega
      · simp only [settle, advance, ite_eq_right e]
        refine ⟨ordered, fun sameVersion => ?_⟩
        have le := monotone sameVersion
        split <;> omega
    · exact ⟨Nat.le_refl _, fun _ => Nat.le_refl _⟩

theorem funded {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Accepts s p) :
    p.anchor.version p.payer = s.live.version p.payer ∧ p.amount ≤ s.live.funds p.payer :=
  eligible_funded inv ok.eligible

theorem preserve {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Accepts s p) :
    Valid (settle s p) := eligible_preserve inv ok.eligible

def total (a : Snapshot n) := ((List.finRange n).map a.funds).sum

private theorem add_one (xs : List (Member n)) (unique : xs.Nodup)
    (f : Member n → Nat) (j : Member n) (amount : Nat) :
    (xs.map (fun i => f i + if i = j then amount else 0)).sum =
    (xs.map f).sum + if j ∈ xs then amount else 0 := by
  induction xs with
  | nil => simp
  | cons x xs ih =>
    obtain ⟨absent, rest⟩ := List.nodup_cons.mp unique
    simp only [List.map_cons, List.sum_cons, ih rest, List.mem_cons]
    by_cases same : x = j
    · subst x
      simp [absent]
      omega
    · simp [same, Ne.symm same, Nat.add_assoc]

theorem conserved {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Accepts s p) :
    total (settle s p).live = total s.live := by
  have enough := (funded inv ok).2
  have distinct := ok.2.1
  have identity : (fun i => (settle s p).live.funds i + if i = p.payer then p.amount else 0)
      = (fun i => s.live.funds i + if i = p.payee then p.amount else 0) := by
    funext i
    by_cases sender : i = p.payer
    · subst i
      simp [settle, advance, distinct, Nat.sub_add_cancel enough]
    · simp [settle, advance, sender]
      split <;> simp_all
  have eq := congrArg (fun f => ((List.finRange n).map f).sum) identity
  simp only [add_one _ (List.nodup_finRange n), List.mem_finRange, ↓reduceIte] at eq
  exact Nat.add_right_cancel eq

private theorem member_bound (xs : List (Member n)) (f : Member n → Nat) (i : Member n)
    (present : i ∈ xs) : f i ≤ (xs.map f).sum := by
  induction xs with
  | nil => simp at present
  | cons x xs ih =>
    simp only [List.map_cons, List.sum_cons]
    rcases List.mem_cons.mp present with rfl | inside
    · omega
    · have := ih inside
      omega

inductive Reachable (b : Member n → Nat) : Ledger n → Prop
  | genesis : Reachable b (initial b)
  | step {s : Ledger n} {p : Payment n} :
      Reachable b s → Accepts s p → Reachable b (settle s p)

theorem reachable_safe {b : Member n → Nat} {s : Ledger n} (h : Reachable b s) :
    Valid s ∧ total s.live = total (initial b).live := by
  induction h with
  | genesis => exact ⟨initial_valid b, rfl⟩
  | step _ ok ih => exact ⟨preserve ih.1 ok, (conserved ih.1 ok).trans ih.2⟩

theorem balance_fits {b : Member n → Nat} {s : Ledger n} (h : Reachable b s)
    (supply : total (initial b).live < 2^64) (i : Member n) : s.live.funds i < 2^64 := by
  have le : s.live.funds i ≤ total s.live :=
    member_bound _ s.live.funds i (List.mem_finRange i)
  rw [(reachable_safe h).2] at le
  exact Nat.lt_of_le_of_lt le supply

/-- Any finite sequence of successful calls, possibly including the payer. -/
inductive Runs : Ledger n → List (Payment n) → Ledger n → Prop
  | nil (s) : Runs s [] s
  | cons {s p ps t} : Accepts s p → Runs (settle s p) ps t → Runs s (p :: ps) t

theorem survives_others {s t : Ledger n} {ps : List (Payment n)} {p : Payment n}
    (trace : Runs s ps t) (ok : Accepts s p) (others : ∀ q ∈ ps, p.payer ≠ q.payer) :
    Accepts t p := by
  induction trace with
  | nil => exact ok
  | @cons s q tail t _ _ ih =>
    apply ih
    · exact ⟨Or.inl ok.1, ok.2.1, ok.2.2.1, ok.2.2.2.1,
        fun h => h.elim ok.2.2.2.2 (fun pair => others q (by simp) pair.1)⟩
    · exact fun r hr => others r (by simp [hr])

theorem spent_persists {s t : Ledger n} {ps : List (Payment n)} {i : Member n} {v : Nat}
    (trace : Runs s ps t) (used : s.spent i v) : t.spent i v := by
  induction trace with
  | nil => exact used
  | cons _ _ ih => exact ih (Or.inl used)

theorem excludes_competing_spend {s t : Ledger n} {ps : List (Payment n)} {p q : Payment n}
    (_ok : Accepts s p) (trace : Runs (settle s p) ps t) (owner : q.payer = p.payer)
    (same : q.anchor.version q.payer = p.anchor.version p.payer) : ¬Accepts t q := by
  have used : (settle s p).spent q.payer (q.anchor.version q.payer) := Or.inr ⟨owner, same⟩
  exact fun accepted => accepted.2.2.2.2 (spent_persists trace used)

theorem next_payment {s : Ledger n} {p : Payment n} (inv : Valid s) (ok : Accepts s p)
    (i j : Member n) (different : i ≠ j) (amount : Nat) (positive : 0 < amount)
    (enough : amount ≤ (settle s p).live.funds i) :
    Accepts (settle s p) ⟨(settle s p).live, i, j, amount⟩ := by
  have fresh := preserve inv ok
  exact ⟨fresh.recorded, different, positive, enough,
    fun h => Nat.lt_irrefl _ ((fresh.tags i _).mp h)⟩

def tag (p : Payment n) := (p.payer, p.anchor.version p.payer)

theorem excludes_prior_tag {s t : Ledger n} {ps : List (Payment n)} {i : Member n} {v : Nat}
    (trace : Runs s ps t) (used : s.spent i v) : (i, v) ∉ ps.map tag := by
  induction trace with
  | nil => simp
  | @cons s p ps t ok _ ih =>
    simp only [List.map_cons, List.mem_cons, tag, Prod.mk.injEq]
    rintro (⟨rfl, rfl⟩ | later)
    · exact ok.2.2.2.2 used
    · exact ih (Or.inl used) later

/-- Equality among tags of successful calls alone reveals no repetitions.
Failed calls, proof contents and the choice of anchor are outside this projection. -/
theorem distinct_accepted_tags {s t : Ledger n} {ps : List (Payment n)}
    (trace : Runs s ps t) : (ps.map tag).Nodup := by
  induction trace with
  | nil => simp
  | cons _ rest ih =>
    rw [List.map_cons, List.nodup_cons]
    exact ⟨excludes_prior_tag rest (Or.inr ⟨rfl, rfl⟩), ih⟩

/-- Distinct payers can share a reference, including reciprocal transfers.
The intermediate snapshot sets can depend on the order of execution. -/
theorem different_payers_commute {s : Ledger n} {p q : Payment n}
    (inv : Valid s) (left : Accepts s p) (right : Accepts s q) (distinct : p.payer ≠ q.payer) :
    Accepts (settle s p) q ∧ Accepts (settle s q) p ∧
    (settle (settle s p) q).live = (settle (settle s q) p).live := by
  have hp := (funded inv left).2
  have hq := (funded inv right).2
  refine ⟨survives_others (.cons left (.nil _)) right (by simp [Ne.symm distinct]),
    survives_others (.cons right (.nil _)) left (by simp [distinct]), ?_⟩
  have balances : (advance (advance s.live p) q).funds =
      (advance (advance s.live q) p).funds := by
    funext i
    simp only [advance]
    by_cases e : i = p.payer
    · subst i
      simp only [ite_eq_right distinct, ↓reduceIte]
      split <;> omega
    by_cases f : i = q.payer
    · subst i
      simp only [ite_eq_right e, ↓reduceIte]
      split <;> omega
    simp only [ite_eq_right e, ite_eq_right f]
    split <;> split <;> omega
  have versions : (advance (advance s.live p) q).version =
      (advance (advance s.live q) p).version := by
    funext i
    simp only [advance]
    split <;> split <;> simp_all
  generalize hb : advance (advance s.live p) q = a at balances versions
  generalize hc : advance (advance s.live q) p = b at balances versions
  change advance (advance s.live p) q = advance (advance s.live q) p
  rw [hb, hc]
  cases a
  cases b
  simp_all

end Perc20.PrivateTransfer
