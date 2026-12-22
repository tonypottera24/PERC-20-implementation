import Perc20.PrivateTransfer

namespace Perc20.PrivateTransfer
namespace Refinement

/- All information about cryptographic checks is abstracted at the boundary.
The ledger and the specification both receive authenticated openings. The
specification has neither a spent-tag set nor a tag-based acceptance rule. -/
open Classical
noncomputable section
variable {n : Nat}

structure State (n : Nat) where
  now : Snapshot n
  history : Snapshot n → Prop

def project (s : Ledger n) : State n := ⟨s.live, s.known⟩

/-- Admissibility at the reference, excluding the one-use check. -/
def prepared (u : State n) (p : Payment n) : Prop :=
  u.history p.anchor ∧ p.payer ≠ p.payee ∧ 0 < p.amount ∧
  p.amount ≤ p.anchor.funds p.payer ∧ p.anchor.funds p.payer < 2^64 ∧
  p.anchor.version p.payer + 1 < 2^64

def allow (s : Ledger n) (p : Payment n) : Prop :=
  prepared (project s) p ∧ ¬s.spent p.payer (p.anchor.version p.payer)

def idealAllow (u : State n) (p : Payment n) : Prop :=
  prepared u p ∧ p.anchor.version p.payer = u.now.version p.payer ∧
  p.amount ≤ u.now.funds p.payer

theorem authenticated {s : Ledger n} {p : Payment n} (ok : allow s p) : Accepts s p :=
  ⟨ok.1.1, ok.1.2.1, ok.1.2.2.1, ok.1.2.2.2.1, ok.2⟩

theorem equivalent {s : Ledger n} (inv : Valid s) (p : Payment n) :
    allow s p ↔ idealAllow (project s) p := by
  constructor
  · intro ok
    exact ⟨ok.1, funded inv (authenticated ok)⟩
  · rintro ⟨preparedAt, same, _⟩
    change p.anchor.version p.payer = s.live.version p.payer at same
    exact ⟨preparedAt, fun used =>
      (Nat.ne_of_lt ((inv.tags _ _).mp used)) same⟩

def update (u : State n) (p : Payment n) : State n :=
  ⟨advance u.now p, fun a => u.history a ∨ a = advance u.now p⟩

def deliver (s : Ledger n) : List (Payment n) → List Bool × Ledger n
  | [] => ([],s)
  | p :: ps =>
    let rest := deliver (if allow s p then settle s p else s) ps
    (decide (allow s p) :: rest.1, rest.2)

def spec (u : State n) : List (Payment n) → List Bool × State n
  | [] => ([],u)
  | p :: ps =>
    let rest := spec (if idealAllow u p then update u p else u) ps
    (decide (idealAllow u p) :: rest.1, rest.2)

/-- Includes stale and competing requests, with the same rejection bits, live
balances, counters and recorded snapshots. Neither side models proof bytes. -/
theorem trace_refines {s : Ledger n} (inv : Valid s) (ps : List (Payment n)) :
    ((deliver s ps).1, project (deliver s ps).2) = spec (project s) ps := by
  induction ps generalizing s with
  | nil => rfl
  | cons p ps ih =>
    by_cases ok : allow s p
    · have eq := ih (preserve inv (authenticated ok))
      have yes := (equivalent inv p).mp ok
      have proj : project (settle s p) = update (project s) p := rfl
      simp only [deliver, spec, ok, yes, ↓reduceIte, decide_true, ← proj, ← eq]
    · have no := mt (equivalent inv p).mpr ok
      simp only [deliver, spec, ok, no, ↓reduceIte, decide_false, ← ih inv]

abbrev Label (n : Nat) := (Member n × Nat) → Nat

/-- Relate the private spent pairs to public handles. Labels may be renamed
independently in the two worlds. -/
def Matches (s : Ledger n) (name : Label n) (seen : List Nat) : Prop :=
  ∀ i v, s.spent i v ↔ name (i,v) ∈ seen

def leak (name : Label n) (s : Ledger n) : List (Payment n) → List (Bool × Nat)
  | [] => []
  | p :: ps =>
    (decide (prepared (project s) p), name (tag p)) ::
      leak name (if allow s p then settle s p else s) ps

/-- Only precheck bits and equality of public labels are needed to reconstruct
accept/reject bits. A failed precheck does not consume a fresh handle. -/
def simulate (seen : List Nat) : List (Bool × Nat) → List Bool
  | [] => []
  | (ready, t) :: rest =>
    if ready = true ∧ t ∉ seen then true :: simulate (t :: seen) rest
    else false :: simulate seen rest

theorem decisions_simulated {s : Ledger n} {name : Label n} {seen : List Nat}
    (unique : Function.Injective name) (matched : Matches s name seen)
    (ps : List (Payment n)) : (deliver s ps).1 = simulate seen (leak name s ps) := by
  induction ps generalizing s seen with
  | nil => rfl
  | cons p ps ih =>
    have test : (decide (prepared (project s) p) = true ∧ name (tag p) ∉ seen) ↔ allow s p := by
      simp [allow, tag, matched p.payer (p.anchor.version p.payer)]
    by_cases ok : allow s p
    · have next : Matches (settle s p) name (name (tag p) :: seen) := by
        intro i v
        simp only [settle, List.mem_cons, tag, unique.eq_iff, Prod.mk.injEq, matched i v]
        exact or_comm
      simp only [deliver, leak, simulate, test, ok, ↓reduceIte, decide_true, ih next]
    · simp only [deliver, leak, simulate, test, ok, ↓reduceIte, decide_false, ih matched]

theorem equal_decisions {b c : Member n → Nat} {ps qs : List (Payment n)}
    {left right : Label n} (l : Function.Injective left) (r : Function.Injective right)
    (same : leak left (initial b) ps = leak right (initial c) qs) :
    (deliver (initial b) ps).1 = (deliver (initial c) qs).1 := by
  have empty (funds : Member n → Nat) (label : Label n) : Matches (initial funds) label [] := by
    intro i v
    simp [initial]
  rw [decisions_simulated l (empty b left), decisions_simulated r (empty c right), same]

/-- Every request passes the checks at its reference. A competing payment may
still fail because another payment has consumed its tag. -/
def allPrepared (s : Ledger n) : List (Payment n) → Prop
  | [] => True
  | p :: ps =>
    prepared (project s) p ∧ allPrepared (if allow s p then settle s p else s) ps

private theorem ready_leak (name : Label n) {s : Ledger n} {ps : List (Payment n)}
    (ready : allPrepared s ps) :
    leak name s ps = (ps.map (name ∘ tag)).map (fun t => (true, t)) := by
  induction ps generalizing s with
  | nil => rfl
  | cons p ps ih =>
    obtain ⟨ok, tail⟩ := ready
    simp only [leak, ok, decide_true, ih tail, List.map_cons, Function.comp_apply]

/-- Start with no spent tags. For prepared histories, equality of the two
sequences of consistently renamed tags suffices, without a decision oracle. -/
theorem prepared_decisions {b c : Member n → Nat} {ps qs : List (Payment n)}
    {left right : Label n} (l : Function.Injective left) (r : Function.Injective right)
    (pReady : allPrepared (initial b) ps) (qReady : allPrepared (initial c) qs)
    (pattern : ps.map (left ∘ tag) = qs.map (right ∘ tag)) :
    (deliver (initial b) ps).1 = (deliver (initial c) qs).1 := by
  apply equal_decisions l r
  rw [ready_leak left pReady, ready_leak right qReady, pattern]

end
end Refinement
end Perc20.PrivateTransfer
