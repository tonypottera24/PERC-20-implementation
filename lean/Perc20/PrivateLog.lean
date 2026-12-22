import Perc20.PrivateWallet
import Perc20.PrivateRelay

namespace Perc20.PrivateTransfer.PrivateLog

/- The records below carry ghost payments for the specification. The circuit
   recognizes a debit by comparing tags. Authenticated credit openings may
   be omitted. Arithmetic is over naturals, and an underflow is excluded
   in the circuit, so the lower bound also covers a failed partial scan. -/
open Refinement
variable {n : Nat}

structure Cursor where
  balance : Nat
  version : Nat
  deriving DecidableEq

def incoming (i : Member n) (p : Payment n) : Nat :=
  if i = p.payee then p.amount else 0

def step (name : Label n) (i : Member n) (claim : Payment n → Nat)
    (c : Cursor) (p : Payment n) : Cursor :=
  if name (tag p) = name (i,c.version) then
    ⟨c.balance - p.amount + claim p, c.version + 1⟩
  else ⟨c.balance + claim p, c.version⟩

def scan (b : Member n → Nat) (name : Label n) (i : Member n)
    (claim : Payment n → Nat) (log : List (Payment n)) : Cursor :=
  log.foldl (step name i claim) ⟨b i,0⟩

/-- Only successful settlements enter the authenticated prefix. References
    may predate their record. Zero-valued cancellations advance the counter. -/
inductive History (b : Member n → Nat) : List (Payment n) → Ledger n → Prop where
  | genesis : History b [] (initial b)
  | append {xs s p} : History b xs s → Eligible s p →
      History b (xs ++ [p]) (settle s p)

variable {b : Member n → Nat} {xs : List (Payment n)} {s : Ledger n}
  {name : Label n} {i : Member n} {claim : Payment n → Nat}

theorem invariant (h : History b xs s) : Valid s ∧ total s.live = total (initial b).live := by
  have tr : Overlap.Wallet.Mixed (initial b) s := by
    induction h with
    | genesis => exact .refl _
    | append _ ok ih => exact .step ih ok
  have mixed := Overlap.Wallet.mixed_safe (initial_valid b) tr
  exact ⟨mixed.1,mixed.2.1⟩

theorem detects {p : Payment n} (unique : Function.Injective name)
    (inv : Valid s) (ok : Eligible s p) :
    name (tag p) = name (i,s.live.version i) ↔ i = p.payer := by
  rw [unique.eq_iff]
  exact ⟨fun eq => (congrArg Prod.fst eq).symm, fun eq => by
    subst i
    exact Prod.ext rfl (eligible_funded inv ok).1⟩

theorem exact_scan (unique : Function.Injective name) (h : History b xs s) (i : Member n) :
    scan b name i (incoming i) xs = ⟨s.live.funds i, s.live.version i⟩ := by
  induction h with
  | genesis => rfl
  | @append xs s p past ok ih =>
    rw [show scan b name i (incoming i) (xs ++ [p]) =
        step name i (incoming i) (scan b name i (incoming i) xs) p by
          simp [scan,List.foldl_append], ih]
    have tagged := detects (i := i) unique (invariant past).1 ok
    have distinct := ok.2.1
    by_cases sender : i = p.payer
    · subst i
      simp [step,tagged,settle,advance,incoming,distinct]
    · simp [step,tagged,settle,advance,incoming,sender]
      split <;> simp_all

/-- Count each credit at most once. The claim function may choose zero
    for any genuine incoming payment. No analogous choice exists for debits. -/
theorem lower (xs : List (Payment n)) (start : Cursor)
    (bounded : ∀ p ∈ xs, claim p ≤ incoming i p) :
    let a := xs.foldl (step name i claim) start
    let b' := xs.foldl (step name i (incoming i)) start
    a.version = b'.version ∧ a.balance ≤ b'.balance := by
  suffices aux : ∀ a b' : Cursor, a.version = b'.version → a.balance ≤ b'.balance →
      (xs.foldl (step name i claim) a).version =
        (xs.foldl (step name i (incoming i)) b').version ∧
      (xs.foldl (step name i claim) a).balance ≤
        (xs.foldl (step name i (incoming i)) b').balance from aux start start rfl (Nat.le_refl _)
  induction xs with
  | nil => exact fun _ _ same le => ⟨same,le⟩
  | cons p ps ih =>
    intro a b' same le
    have bound := bounded p (by simp)
    simp only [List.foldl_cons]
    apply ih (fun q hq => bounded q (by simp [hq]))
    · simp [step,same]
      split <;> rfl
    · simp [step,same]
      split <;> simp <;> omega

theorem scan_bound (unique : Function.Injective name) (h : History b xs s)
    (bounded : ∀ p ∈ xs, claim p ≤ incoming i p) :
    (scan b name i claim xs).version = s.live.version i ∧
    (scan b name i claim xs).balance ≤ s.live.funds i := by
  have l := lower (name := name) xs ⟨b i,0⟩ bounded
  change (scan b name i claim xs).version = (scan b name i (incoming i) xs).version ∧
    (scan b name i claim xs).balance ≤ (scan b name i (incoming i) xs).balance at l
  rw [exact_scan unique h i] at l
  exact l

/-- A witness for an older prefix plus a fresh nullifier suffices for
    settlement on the current log. Capacity is an independent contract check. -/
theorem from_prefix {p : Payment n} {live : Ledger n}
    (unique : Function.Injective name) (h : History b xs s)
    (bounded : ∀ q ∈ xs, claim q ≤ incoming p.payer q)
    (within : p.amount ≤ (scan b name p.payer claim xs).balance)
    (anchor : p.anchor = s.live) (known : live.known p.anchor)
    (other : p.payer ≠ p.payee) (inv : Valid live)
    (fresh : ¬live.spent p.payer (scan b name p.payer claim xs).version) :
    Eligible live p ∧ p.amount ≤ live.live.funds p.payer := by
  obtain ⟨version,funds⟩ := scan_bound unique h bounded
  rw [version,← anchor] at fresh
  have affordable := Nat.le_trans within funds
  rw [← anchor] at affordable
  have ok : Eligible live p := ⟨known,other,affordable,fresh⟩
  exact ⟨ok,(eligible_funded inv ok).2⟩


/-- Opening each boundary to the same account and cursor allows sequential
    replay in any partition of the authenticated prefix. -/
theorem concatenate (segments : List (List (Payment n))) (c : Cursor) :
    segments.foldl (fun state records => records.foldl (step name i claim) state) c =
      segments.flatten.foldl (step name i claim) c := by
  induction segments generalizing c with
  | nil => rfl
  | cons x xs ih => simp [List.foldl_append,ih]

theorem segmented_bound {segments : List (List (Payment n))}
    (unique : Function.Injective name) (h : History b segments.flatten s)
    (bounded : ∀ q ∈ segments.flatten, claim q ≤ incoming i q) :
    let c := segments.foldl (fun state records =>
      records.foldl (step name i claim) state) (Cursor.mk (b i) 0)
    c.version = s.live.version i ∧ c.balance ≤ s.live.funds i := by
  rw [concatenate]
  exact scan_bound unique h bounded

/-- A passive recipient also recognizes a zero-valued notice. No role or
    amount is projected for a payment between hidden endpoints. -/
def disclosure (passive : Member n → Bool) (p : Payment n) : Option (Member n × Nat) :=
  if passive p.payee then some (p.payee,p.amount) else none

abbrev Header (n : Nat) := Nat × Option (Member n × Nat)

inductive Action (n : Nat) where
  | offer (handle reference : Nat) (p : Payment n)
  | deliver (handle : Nat)

def projectEvent (passive : Member n → Bool) (name : Label n) :
    Action n → Relay.Event (Header n)
  | .offer j h p => .issue j (name (tag p)) (h,disclosure passive p)
  | .deliver j => .deliver j

/-- The two histories may use unrelated account indices. They agree on
    public scheduling, reference positions, and the pattern of tag reuse. -/
inductive Paired (passive : Member n → Bool) (l r : Label n) :
    List (Action n) → List (Action n) → Prop where
  | nil : Paired passive l r [] []
  | hidden {j h p q xs ys} :
    passive p.payer = false → passive q.payer = false →
    passive p.payee = false → passive q.payee = false →
    l (tag p) = r (tag q) → Paired passive l r xs ys →
    Paired passive l r (.offer j h p :: xs) (.offer j h q :: ys)
  | exposed {j h p q xs ys} :
    passive p.payer = false → passive q.payer = false →
    passive p.payee = true → p.payee = q.payee → p.amount = q.amount →
    l (tag p) = r (tag q) → Paired passive l r xs ys →
    Paired passive l r (.offer j h p :: xs) (.offer j h q :: ys)
  | send {j xs ys} : Paired passive l r xs ys →
    Paired passive l r (.deliver j :: xs) (.deliver j :: ys)

variable {passive : Member n → Bool} {l r : Label n} {u v : List (Action n)}

theorem equal_events (h : Paired passive l r u v) :
    u.map (projectEvent passive l) = v.map (projectEvent passive r) := by
  induction h with
  | nil => rfl
  | hidden _ _ a b same _ ih => simp [projectEvent,disclosure,a,b,same,ih]
  | exposed _ _ _ payee value same _ ih => simp [projectEvent,disclosure,payee,value,same,ih]
  | send _ ih => simp [projectEvent,ih]

/-- Deterministic replay with one shared rendering algorithm and random tape.
    The change from actual proofs and ciphertexts to this renderer is external. -/
theorem equal_simulations {β σ : Type} (h : Paired passive l r u v)
    (renderer : Relay.Renderer (Header n) β σ) (coins : σ) :
    Relay.simulate renderer coins (fun _ => none) [] (u.map (projectEvent passive l)) =
    Relay.simulate renderer coins (fun _ => none) [] (v.map (projectEvent passive r)) := by
  rw [equal_events h]

end Perc20.PrivateTransfer.PrivateLog
