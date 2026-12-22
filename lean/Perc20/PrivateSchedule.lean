import Perc20.PrivateRefinement

namespace Perc20.PrivateTransfer.Refinement.Schedule

/- The issuer may prepare several packets before the relay chooses one.
A packet handle is immutable. Delivery leaves it available for retransmission.
The trees model choices conditional on earlier decision bits, not proof bytes. -/
open Classical
noncomputable section
variable {n : Nat}

abbrev Queue (n : Nat) := Nat → Option (Payment n)

def put (q : Queue n) (i : Nat) (p : Payment n) : Queue n :=
  fun j => if j = i then some p else q j

inductive Plan (n : Nat) where
  | stop
  | prepare (i : Nat) (p : Payment n) (next : Bool → Plan n)
  | send (i : Nat) (next : Bool → Plan n)

structure Engine (n : Nat) (α : Type) where
  read : α → State n
  eligible : α → Payment n → Prop
  debit : α → Payment n → α

def tagged : Engine n (Ledger n) :=
  ⟨project, fun s p => ¬s.spent p.payer (p.anchor.version p.payer), settle⟩

def direct : Engine n (State n) :=
  ⟨id, fun u p => p.anchor.version p.payer = u.now.version p.payer ∧
    p.amount ≤ u.now.funds p.payer, update⟩

/-- Decisions in order, final abstract state for the refinement proof,
and the queue available to subsequent schedules. -/
def run {α : Type} (e : Engine n α) (s : α) (q : Queue n) :
    Plan n → List Bool × State n × Queue n
  | .stop => ([], e.read s, q)
  | .prepare i p next =>
    let ok := decide (q i = none ∧ prepared (e.read s) p)
    let rest := run e s (if ok then put q i p else q) (next ok)
    (ok :: rest.1, rest.2)
  | .send i next =>
    let ok := decide (∃ p, q i = some p ∧ e.eligible s p)
    let after := match q i with
      | none => s
      | some p => if ok then e.debit s p else s
    let rest := run e after q (next ok)
    (ok :: rest.1, rest.2)

def Ready (s : Ledger n) (q : Queue n) : Prop :=
  ∀ i p, q i = some p → prepared (project s) p

theorem retained {s : Ledger n} {q : Queue n} (h : Ready s q) (p : Payment n) :
    Ready (settle s p) q := by
  intro i a eq
  have r := h i a eq
  exact ⟨Or.inl r.1, r.2⟩

theorem scheduled_refines {s : Ledger n} {q : Queue n} (valid : Valid s)
    (ready : Ready s q) (tree : Plan n) :
    run tagged s q tree = run direct (project s) q tree := by
  induction tree generalizing s q with
  | stop => rfl
  | prepare i p next ih =>
    by_cases ok : q i = none ∧ prepared (project s) p
    · have added : Ready s (put q i p) := by
        intro j a eq
        by_cases hj : j = i
        · simp [put, hj] at eq
          exact eq ▸ ok.2
        · exact ready j a (by simpa [put, hj] using eq)
      simp only [run, show tagged.read s = project s from rfl,
        show direct.read (project s) = project s from rfl, ok, and_self, decide_true, ↓reduceIte,
        ih true valid added]
    · simp only [run, show tagged.read s = project s from rfl,
        show direct.read (project s) = project s from rfl, ok, decide_false, Bool.false_eq_true,
        ↓reduceIte, ih false valid ready]
  | send i next ih =>
    cases eq : q i with
    | none => simp [run, eq, ih false valid ready]
    | some p =>
      have pre := ready i p eq
      have agree : tagged.eligible s p ↔ direct.eligible (project s) p := by
        exact ⟨fun fresh => (equivalent valid p |>.mp ⟨pre, fresh⟩).2,
          fun current => (equivalent valid p |>.mpr ⟨pre, current⟩).2⟩
      by_cases ok : tagged.eligible s p
      · have inv := preserve valid (authenticated (p := p) ⟨pre, ok⟩)
        have step := ih true inv (retained ready p)
        have same : direct.debit (project s) p = project (settle s p) := rfl
        have act : tagged.debit s p = settle s p := rfl
        simp [run, eq, ok, agree.mp ok, same, act, step]
      · simp [run, eq, ok, mt agree.mpr ok, ih false valid ready]

theorem from_genesis (b : Member n → Nat) (tree : Plan n) :
    run tagged (initial b) (fun _ => none) tree =
      run direct (project (initial b)) (fun _ => none) tree :=
  scheduled_refines (initial_valid b) (by intro i p h; cases h) tree

end
end Perc20.PrivateTransfer.Refinement.Schedule
