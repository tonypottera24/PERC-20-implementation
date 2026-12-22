import Perc20.PrivateLog
import Perc20.PrivateSchedule
import Perc20.PrivateHybrid

namespace Perc20.PrivateTransfer.PrivateLog.Online

/- A log reference is the height of a successful prefix, independently of
   the handle that produced it. Issuers use complete authenticated openings.
   A fixed renderer includes its random tape. No claim about concrete proofs
   or encodings follows from treating it as a common abstract machine. -/
open Classical Refinement Refinement.Schedule
noncomputable section
variable {n : Nat} {α β σ : Type}

abbrev Book (n : Nat) := List (Snapshot n)
abbrev Public (n : Nat) (β σ : Type) := Relay.Renderer (Header n) β σ

def admissible (passive : Member n → Bool) (u : State n) (book : Book n) (h : Nat)
    (p : Payment n) :=
  book[h]? = some p.anchor ∧ u.history p.anchor ∧ p.payer ≠ p.payee ∧
  passive p.payer = false ∧ p.amount ≤ p.anchor.funds p.payer ∧
  p.anchor.funds p.payer < 2^64 ∧ p.anchor.version p.payer + 1 < 2^64

/-- The application can branch on its private response and the relay's output.
    A snapshot packages the per-wallet private updates for the environment.
    Only the projected header reaches the public renderer. -/
inductive Plan (n : Nat) (β : Type) where
  | stop
  | offer (j h : Nat) (p : Payment n) (next : Option β → Plan n β)
  | deliver (j : Nat) (next : β → Option (Snapshot n) → Plan n β)

structure Result (n : Nat) (β : Type) where
  events : List (Relay.Event (Header n))
  replies : List β
  updates : List (Option (Snapshot n))
  book : Book n

def emit (ev : Relay.Event (Header n)) (reply : β) (notes : Option (Snapshot n))
    (rest : Result n β) : Result n β :=
  { rest with events := ev :: rest.events, replies := reply :: rest.replies,
              updates := notes :: rest.updates }

def play (e : Engine n α) (passive : Member n → Bool) (name : Label n)
    (r : Public n β σ) (s : α) (book : Book n) (z : σ) (q : Relay.Cache (Payment n) β) :
    Plan n β → Result n β
  | .stop => ⟨[],[],[],book⟩
  | .offer j h p next =>
    if q j = none ∧ admissible passive (e.read s) book h p then
      let hdr := (h, disclosure passive p)
      let label := name (tag p)
      let out := r.issue z j label hdr
      emit (.issue j label hdr) out.2 none
        (play e passive name r s book out.1 (Relay.store q j p out.2) (next (some out.2)))
    else play e passive name r s book z q (next none)
  | .deliver j next =>
    let ok := decide (∃ p b, q j = some (p,b) ∧ e.eligible s p)
    let out := r.receipt z j ((q j).map Prod.snd) ok
    let after := match q j with
      | none => s
      | some (p,_) => if ok then e.debit s p else s
    let notes := if ok then some (e.read after).now else none
    let books := if ok then book ++ [(e.read after).now] else book
    emit (.deliver j) out.2 notes
      (play e passive name r after books out.1 q (next out.2 notes))

/-- Each continuation sees the same result under both guards. The relay
    can compute its replies from issued labels, heights, passive disclosures
    and deliveries, without being supplied a sequence of outcomes. -/
theorem online {s : Ledger n} {q : Relay.Cache (Payment n) β} {seen : List Nat}
    {name : Label n} (unique : Function.Injective name)
    (inv : Valid s) (ready : Relay.ready s q) (agree : Matches s name seen)
    (passive : Member n → Bool) (r : Public n β σ) (book : Book n) (z : σ)
    (tree : Plan n β) :
    let t := play tagged passive name r s book z q tree
    t = play direct passive name r (project s) book z q tree ∧
    t.replies = Relay.simulate r z (Relay.erase name q) seen t.events := by
  induction tree generalizing s q seen book z with
  | stop => exact ⟨rfl,rfl⟩
  | offer j h p next ih =>
    by_cases ok : q j = none ∧ admissible passive (project s) book h p
    · have added (b : β) : Relay.ready s (Relay.store q j p b) := by
        intro i a w eq
        by_cases same : i = j
        · simp [Relay.store,same] at eq
          obtain ⟨_,known,distinct,_,funds,_⟩ := ok.2
          exact eq.1 ▸ (show Relay.preparedAt s p from ⟨known,distinct,funds⟩)
        · exact ready i a w (by simpa [Relay.store,same] using eq)
      let out := r.issue z j (name (tag p)) (h,disclosure passive p)
      have rest := ih (some out.2) inv (added out.2) agree book out.1
      simp only [play, show tagged.read s = project s from rfl,
        show direct.read (project s) = project s from rfl, ite_eq_left ok]
      exact ⟨congrArg (emit _ _ _) rest.1, by
        simp only [emit, Relay.simulate, ← Relay.erase_store]
        exact congrArg (List.cons _) rest.2⟩
    · simp only [play, show tagged.read s = project s from rfl,
        show direct.read (project s) = project s from rfl, ite_eq_right ok]
      exact ih none inv ready agree book z
  | deliver j next ih =>
    cases eq : q j with
    | none =>
      have absent : Relay.erase name q j = none := by simp [Relay.erase,eq]
      have rest := ih (r.receipt z j none false).2 none inv ready agree book
        (r.receipt z j none false).1
      simp only [play, eq, reduceCtorEq, false_and, exists_false, decide_false,
        Option.map_none, Bool.false_eq_true, ↓reduceIte, emit, Relay.simulate, absent]
      exact ⟨congrArg (emit _ _ _) rest.1, congrArg (List.cons _) rest.2⟩
    | some item =>
      obtain ⟨p,b⟩ := item
      have hit : Relay.erase name q j = some (name (tag p),b) := by simp [Relay.erase,eq]
      have pre := ready j p b eq
      have test : tagged.eligible s p ↔ name (tag p) ∉ seen := not_congr (agree _ _)
      have same : direct.eligible (project s) p ↔ name (tag p) ∉ seen :=
        Relay.decision inv agree pre
      by_cases fresh : name (tag p) ∉ seen
      · have yes : Eligible s p := ⟨pre.1,pre.2.1,pre.2.2,test.mpr fresh⟩
        have kept : Relay.ready (settle s p) q := by
          intro i a w h
          have old := ready i a w h
          exact ⟨Or.inl old.1,old.2⟩
        have used : Matches (settle s p) name (name (tag p) :: seen) := by
          intro i d
          simp only [settle, List.mem_cons, tag, unique.eq_iff, Prod.mk.injEq, agree i d]
          exact or_comm
        have rest := ih (r.receipt z j (some b) true).2 (some (settle s p).live)
          (eligible_preserve inv yes) kept used (book ++ [(settle s p).live])
          (r.receipt z j (some b) true).1
        have action : direct.debit (project s) p = project (settle s p) := rfl
        simp [play,eq,test.mpr fresh,same.mpr fresh,
          action, show tagged.debit s p = settle s p from rfl]
        refine ⟨congrArg (emit _ _ _) rest.1, ?_⟩
        simp [emit,Relay.simulate,hit,fresh]
        exact rest.2
      · have rest := ih (r.receipt z j (some b) false).2 none inv ready agree book
          (r.receipt z j (some b) false).1
        simp [play,eq,mt test.mp fresh,mt same.mp fresh]
        refine ⟨congrArg (emit _ _ _) rest.1, ?_⟩
        simp [emit,Relay.simulate,hit,Classical.byContradiction fresh]
        exact rest.2

theorem from_genesis (b : Member n → Nat) (passive : Member n → Bool)
    {name : Label n} (unique : Function.Injective name)
    (r : Public n β σ) (z : σ) (tree : Plan n β) :
    let t := play tagged passive name r (initial b) [(initial b).live] z (fun _ => none) tree
    let u := play direct passive name r (project (initial b)) [(initial b).live] z (fun _ => none) tree
    t = u ∧ t.replies = Relay.simulate r z (fun _ => none) [] u.events := by
  have h := online (q := fun _ => none) (seen := []) unique (initial_valid b)
    (by intro i p w e; cases e) (by intro i d; simp [initial]) passive r [(initial b).live] z tree
  exact ⟨h.1, h.1 ▸ h.2⟩

/-- Only addition of the assumed whole-session bounds is mechanized. -/
theorem session_gap (real clean proofs tags shared ideal B Z F D C : Rat)
    (a : Hybrid.Gap real clean B) (b : Hybrid.Gap clean proofs Z)
    (c : Hybrid.Gap proofs tags F) (d : Hybrid.Gap tags shared D)
    (e : Hybrid.Gap shared ideal C) :
    Hybrid.Gap real ideal (B + Z + F + D + C) :=
  (((a.chain b).chain c).chain d).chain e

end
end Perc20.PrivateTransfer.PrivateLog.Online
