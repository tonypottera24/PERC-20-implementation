import Perc20.PrivateSchedule

namespace Perc20.PrivateTransfer.Overlap

/- A view can change at every preparation. Positions come from a single
authenticated registry. Authentication and encryption are external premises. -/
variable {n : Nat}

structure Request (n : Nat) where
  width : Nat
  atId : Member width → Member n
  unique : ∀ i j, atId i = atId j → i = j
  record : Snapshot n
  sender : Member width
  receiver : Member width
  value : Nat

def restrictTo (p : Request n) (a : Snapshot n) : Snapshot p.width :=
  ⟨fun i => a.funds (p.atId i), fun i => a.version (p.atId i)⟩

def localPayment (p : Request n) : Payment p.width :=
  ⟨restrictTo p p.record, p.sender, p.receiver, p.value⟩

def lift (p : Request n) : Payment n :=
  ⟨p.record, p.atId p.sender, p.atId p.receiver, p.value⟩

theorem positions (p : Request n) (i j : Member p.width) :
    p.atId i = p.atId j ↔ i = j := ⟨p.unique i j, congrArg p.atId⟩

/-- A transaction changes its selected rows exactly as a local transfer
applied to the current projection, even when prepared on an older one. -/
theorem selected (p : Request n) (a : Snapshot n) :
    restrictTo p (advance a (lift p)) = advance (restrictTo p a) (localPayment p) := by
  simp [restrictTo, advance, lift, localPayment, positions]
  exact ⟨rfl, rfl⟩

theorem outside (p : Request n) (a : Snapshot n) (i : Member n)
    (away : ∀ j, i ≠ p.atId j) :
    (advance a (lift p)).funds i = a.funds i ∧
    (advance a (lift p)).version i = a.version i := by
  simp [advance, lift, away]

def localGuard (s : Ledger n) (p : Request n) : Prop :=
  let a := restrictTo p p.record
  s.known p.record ∧ p.sender ≠ p.receiver ∧ 0 < p.value ∧
  p.value ≤ a.funds p.sender ∧ a.funds p.sender < 2^64 ∧
  a.version p.sender + 1 < 2^64 ∧
  ¬s.spent (p.atId p.sender) (a.version p.sender)

theorem guard (s : Ledger n) (p : Request n) :
    localGuard s p ↔ Refinement.allow s (lift p) := by
  simp [localGuard, restrictTo, Refinement.allow, Refinement.prepared, Refinement.project,
    lift, positions, and_assoc]

theorem ideal_guard {s : Ledger n} (inv : Valid s) (p : Request n) :
    localGuard s p ↔ Refinement.idealAllow (Refinement.project s) (lift p) :=
  (guard s p).trans (Refinement.equivalent inv _)

theorem conflict {s t : Ledger n} {p q : Request n} {ps : List (Request n)}
    (accepted : localGuard s p) (later : Runs (settle s (lift p)) (ps.map lift) t)
    (owner : q.atId q.sender = p.atId p.sender)
    (same : (localPayment q).anchor.version q.sender =
      (localPayment p).anchor.version p.sender) : ¬localGuard t q := by
  intro h
  exact excludes_competing_spend (p := lift p) (q := lift q)
    (Refinement.authenticated ((guard _ _).mp accepted)) later owner same
    (Refinement.authenticated ((guard _ _).mp h))

theorem survives {s t : Ledger n} {p : Request n} {ps : List (Request n)}
    (accepted : localGuard s p) (trace : Runs s (ps.map lift) t)
    (others : ∀ q ∈ ps, p.atId p.sender ≠ q.atId q.sender) : localGuard t p := by
  obtain ⟨pre, fresh⟩ := (guard s p).mp accepted
  have valid := survives_others trace (Refinement.authenticated (p := lift p) ⟨pre, fresh⟩)
    (by intro r hr; obtain ⟨q, hq, rfl⟩ := List.mem_map.mp hr; exact others q hq)
  exact (guard t p).mpr ⟨⟨valid.1, pre.2⟩, valid.2.2.2.2⟩

/-- Equality leakage can identify the payer if two disclosed lists
intersect at a single index. This also applies to unexecuted requests. -/
theorem singleton_intersection (p q : Request n) (only : Member n)
    (one : ∀ i j, p.atId i = q.atId j → p.atId i = only)
    (same : tag (lift p) = tag (lift q)) : p.atId p.sender = only :=
  one p.sender q.sender (congrArg Prod.fst same)

/-- The implementation uses a reversible word encoding for the counter. -/
theorem decode_word (x mask : BitVec 256) : (x ^^^ mask) ^^^ mask = x := by
  simp [BitVec.xor_assoc]

open Refinement.Schedule

inductive Script (n : Nat) where
  | stop
  | prepare (handle : Nat) (p : Request n) (next : Bool → Script n)
  | send (handle : Nat) (next : Bool → Script n)

def erase : Script n → Plan n
  | .stop => .stop
  | .prepare i p next => .prepare i (lift p) (fun r => erase (next r))
  | .send i next => .send i (fun r => erase (next r))

theorem schedule (b : Member n → Nat) (script : Script n) :
    run tagged (initial b) (fun _ => none) (erase script) =
    run direct (Refinement.project (initial b)) (fun _ => none) (erase script) :=
  from_genesis b (erase script)

end Perc20.PrivateTransfer.Overlap
