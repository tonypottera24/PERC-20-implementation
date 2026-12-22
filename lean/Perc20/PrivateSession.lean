import Perc20.PrivateWallet
import Perc20.PrivateReceipt
import Perc20.PrivateRelay

namespace Perc20.PrivateTransfer.Session

/- One chain and registry per session. An authenticated application proposes
   a private request. Its local policy (including pinning, if used) can
   restrict this tree further. The renderer sees only the projection below.
   Its random tape is fixed for the pathwise equality, not for the hybrids. -/
open Classical Refinement Refinement.Schedule Overlap
noncomputable section
variable {n : Nat} {α β σ : Type}

structure Policy (n : Nat) where
  supported : Nat → Prop
  cancellation : Nat → Prop
  passive : Member n → Bool

structure Header (n : Nat) where
  reference : Nat
  slots : List (Member n × Option Nat)

abbrev Archive (n : Nat) := Nat → Option (Snapshot n)
abbrev Updates (n : Nat) := Member n → Receipt.Opening
abbrev Public (n : Nat) (β σ : Type) := Relay.Renderer (Header n) β σ

def slot (c : Policy n) (p : Payment n) (i : Member n) : Member n × Option Nat :=
  (i, if c.passive i then some (Receipt.credit p i) else none)

def header (c : Policy n) (a : Nat) (r : Request n) : Header n :=
  ⟨a, (Wallet.indices r).map (slot c (lift r))⟩

def authorized (c : Policy n) (u : State n) (book : Archive n) (a : Nat) (r : Request n) :=
  let p := lift r
  book a = some p.anchor ∧ u.history p.anchor ∧ c.supported r.width ∧
  (∀ i j, i < j → r.atId i < r.atId j) ∧ p.payer ≠ p.payee ∧
  c.passive p.payer = false ∧ (0 < p.amount ∨ c.cancellation r.width) ∧
  p.amount ≤ p.anchor.funds p.payer ∧ p.anchor.funds p.payer < 2^64 ∧
  p.anchor.version p.payer + 1 < 2^64

theorem prepared {s : Ledger n} {c : Policy n} {book : Archive n} {a : Nat} {r : Request n}
    (h : authorized c (project s) book a r) : Relay.preparedAt s (lift r) := by
  obtain ⟨_,known,_,_,distinct,_,_,funds,_⟩ := h
  exact ⟨known,distinct,funds⟩

theorem passive_slot {u : State n} {c : Policy n} {book : Archive n} {a : Nat}
    {r : Request n} {i : Member n} (ok : authorized c u book a r) (pass : c.passive i = true) :
    i ≠ (lift r).payer ∧
    slot c (lift r) i = (i, some (Receipt.credit (lift r) i)) ∧
    (advance u.now (lift r)).funds i = u.now.funds i + Receipt.credit (lift r) i ∧
    (advance u.now (lift r)).version i = u.now.version i := by
  obtain ⟨_,_,_,_,_,active,_⟩ := ok
  have away : i ≠ (lift r).payer := by intro eq; rw [eq,active] at pass; contradiction
  simp [slot, pass, advance, away, Receipt.credit]
  split <;> simp_all

theorem cancellation_slots (c : Policy n) (a : Nat) (r : Request n) (zero : r.value = 0) :
    header c a r = ⟨a,(Wallet.indices r).map fun i =>
      (i, if c.passive i then some 0 else none)⟩ := by
  simp [header,slot,Receipt.credit,lift,zero]

/-- The continuation has separate public and private inputs. Only the
    addressed wallet receives its component of the private update. -/
inductive Plan (n : Nat) (β : Type) where
  | stop
  | offer (h a : Nat) (r : Request n) (next : Option β → Plan n β)
  | deliver (h : Nat) (next : β → Option (Updates n) → Plan n β)

structure Result (n : Nat) (β : Type) where
  events : List (Relay.Event (Header n))
  replies : List β
  notifications : List (Option (Updates n))
  finalState : State n
  archive : Archive n

def emit (event : Relay.Event (Header n)) (reply : β) (notes : Option (Updates n))
    (rest : Result n β) : Result n β :=
  { rest with events := event :: rest.events, replies := reply :: rest.replies,
              notifications := notes :: rest.notifications }

def record (book : Archive n) (h : Nat) (a : Snapshot n) : Archive n :=
  fun j => if j = h+1 then some a else book j

def initBook (b : Member n → Nat) : Archive n :=
  fun j => if j = 0 then some (initial b).live else none

def notify (a : Snapshot n) : Updates n := fun i => ⟨a.funds i, a.version i⟩

/-- No caller-provided public metadata. A failed offer is private. The
    public handle is fresh, the archive uses 0 and winning handle plus one. -/
def run (e : Engine n α) (c : Policy n) (name : Label n) (renderer : Public n β σ)
    (s : α) (book : Archive n) (z : σ) (q : Relay.Cache (Payment n) β) :
    Plan n β → Result n β
  | .stop => ⟨[],[],[],e.read s,book⟩
  | .offer i a r next =>
    if q i = none ∧ authorized c (e.read s) book a r then
      let label := name (tag (lift r))
      let info := header c a r
      let out := renderer.issue z i label info
      emit (.issue i label info) out.2 none
        (run e c name renderer s book out.1 (Relay.store q i (lift r) out.2) (next (some out.2)))
    else run e c name renderer s book z q (next none)
  | .deliver i next =>
    let ok := decide (∃ p b, q i = some (p,b) ∧ e.eligible s p)
    let out := renderer.receipt z i ((q i).map Prod.snd) ok
    let after := match q i with
      | none => s
      | some (p,_) => if ok then e.debit s p else s
    let notes := if ok then some (notify (e.read after).now) else none
    let books := if ok then record book i (e.read after).now else book
    emit (.deliver i) out.2 notes (run e c name renderer after books out.1 q (next out.2 notes))

private theorem added {s : Ledger n} {q : Relay.Cache (Payment n) β}
    (valid : Relay.ready s q) (i : Nat) (p : Payment n) (b : β) (ok : Relay.preparedAt s p) :
    Relay.ready s (Relay.store q i p b) := by
  intro j v w h
  by_cases same : j = i
  · simp [Relay.store,same] at h
    exact h.1 ▸ ok
  · exact valid j v w (by simpa [Relay.store,same] using h)

private theorem kept {s : Ledger n} {q : Relay.Cache (Payment n) β}
    (valid : Relay.ready s q) (p : Payment n) : Relay.ready (settle s p) q := by
  intro j v w h
  have old := valid j v w h
  exact ⟨Or.inl old.1, old.2⟩

theorem agreement {s : Ledger n} {q : Relay.Cache (Payment n) β}
    (inv : Valid s) (valid : Relay.ready s q)
    (c : Policy n) (name : Label n) (r : Public n β σ) (book : Archive n) (z : σ)
    (plan : Plan n β) :
    run tagged c name r s book z q plan = run direct c name r (project s) book z q plan := by
  induction plan generalizing s q book z with
  | stop => rfl
  | offer i a p next ih =>
    by_cases ok : q i = none ∧ authorized c (project s) book a p
    · simp only [run, show tagged.read s = project s from rfl,
        show direct.read (project s) = project s from rfl, ite_eq_left ok,
        ih _ inv (added valid i (lift p) _ (prepared ok.2))]
    · simp only [run, show tagged.read s = project s from rfl,
        show direct.read (project s) = project s from rfl, ite_eq_right ok, ih none inv valid]
  | deliver i next ih =>
    cases eq : q i with
    | none => simp [run,eq,ih _ _ inv valid]
    | some item =>
      obtain ⟨p,b⟩ := item
      have pre := valid i p b eq
      have same : tagged.eligible s p ↔ direct.eligible (project s) p := by
        constructor
        · exact fun fresh => eligible_funded inv ⟨pre.1,pre.2.1,pre.2.2,fresh⟩
        · exact fun now used => (Nat.ne_of_lt ((inv.tags _ _).mp used)) now.1
      by_cases ok : tagged.eligible s p
      · have post := eligible_preserve inv (p := p) ⟨pre.1,pre.2.1,pre.2.2,ok⟩
        have action : direct.debit (project s) p = project (settle s p) := rfl
        have see : tagged.read (settle s p) = direct.read (project (settle s p)) := rfl
        simp [run, eq, ok, same.mp ok, action, show tagged.debit s p = settle s p from rfl,
          see, ih _ _ post (kept valid p)]
      · simp [run,eq,ok,mt same.mpr ok,ih _ _ inv valid]


/-- Erase the private queue, ledger, archive and all private replies.
    Replay needs only public events and the common renderer. -/
theorem replay {s : Ledger n} {q : Relay.Cache (Payment n) β} {seen : List Nat}
    {name : Label n} (unique : Function.Injective name) (agree : Matches s name seen)
    (c : Policy n) (r : Public n β σ) (book : Archive n) (z : σ) (plan : Plan n β) :
    let t := run tagged c name r s book z q plan
    t.replies = Relay.simulate r z (Relay.erase name q) seen t.events := by
  induction plan generalizing s q seen book z with
  | stop => rfl
  | offer i a p next ih =>
    by_cases ok : q i = none ∧ authorized c (tagged.read s) book a p
    · simp only [run, ite_eq_left ok, emit, Relay.simulate, ← Relay.erase_store]
      exact congrArg (List.cons _) (ih _ agree _ _)
    · simp only [run, ite_eq_right ok]
      exact ih none agree book z
  | deliver i next ih =>
    cases eq : q i with
    | none =>
      have absent : Relay.erase name q i = none := by simp [Relay.erase,eq]
      simp [run,eq,emit,Relay.simulate,absent,ih _ _ agree]
    | some item =>
      obtain ⟨p,b⟩ := item
      have hit : Relay.erase name q i = some (name (tag p),b) := by simp [Relay.erase,eq]
      have test : tagged.eligible s p ↔ name (tag p) ∉ seen := not_congr (agree _ _)
      by_cases ok : tagged.eligible s p
      · have fresh := test.mp ok
        have used : Matches (tagged.debit s p) name (name (tag p) :: seen) := by
          change Matches (settle s p) _ _
          intro j d
          simp only [settle, List.mem_cons, tag, unique.eq_iff, Prod.mk.injEq, agree j d]
          exact or_comm
        simp [run,eq,emit,Relay.simulate,hit,ok,fresh,ih _ _ used]
      · have spent : name (tag p) ∈ seen := Classical.byContradiction fun h => ok (test.mpr h)
        simp [run,eq,emit,Relay.simulate,hit,ok,spent,ih _ _ agree]

theorem from_genesis (b : Member n → Nat) (c : Policy n) {name : Label n}
    (unique : Function.Injective name) (r : Public n β σ) (z : σ) (plan : Plan n β) :
    let real := run tagged c name r (initial b) (initBook b) z (fun _ => none) plan
    let ideal := run direct c name r (project (initial b)) (initBook b) z (fun _ => none) plan
    real = ideal ∧ real.replies = Relay.simulate r z (fun _ => none) [] ideal.events := by
  have eq := agreement (q := fun _ => none) (initial_valid b)
    (by intro i p w h; cases h) c name r (initBook b) z plan
  refine ⟨eq, ?_⟩
  rw [← eq]
  exact replay (s := initial b) (q := fun _ => none) (seen := []) unique
    (by intro i v; simp [initial]) c r (initBook b) z plan

/-- With static receive-only accounts, only the active part of the
    intersection can contain the payer. This is a support statement,
    independent of any distribution over feasible payers. -/
theorem active_common {c : Policy n} {u v : State n} {a b : Nat} {x y : Archive n}
    {p q : Request n} (left : authorized c u x a p) (right : authorized c v y b q)
    {name : Label n} (unique : Function.Injective name)
    (same : name (tag (lift p)) = name (tag (lift q))) :
    (lift p).payer ∈ Wallet.indices p ∧ (lift p).payer ∈ Wallet.indices q ∧
    c.passive (lift p).payer = false ∧ c.passive (lift q).payer = false := by
  have owner : (lift p).payer = (lift q).payer := congrArg Prod.fst (unique same)
  have member (r : Request n) : (lift r).payer ∈ Wallet.indices r :=
    List.mem_map.mpr ⟨r.sender, List.mem_finRange _, rfl⟩
  exact ⟨member p, owner.symm ▸ member q, left.2.2.2.2.2.1, right.2.2.2.2.2.1⟩


/-- Couple public randomness and use consistently renamed labels. Two private
    plans may branch on different private notifications. Equality is required
    only of their realized online releases and delivery handles. -/
theorem same_view (b d : Member n → Nat) (c : Policy n) {left right : Label n}
    (hl : Function.Injective left) (hr : Function.Injective right)
    (r : Public n β σ) (z : σ) (p q : Plan n β)
    (same : (run direct c left r (project (initial b)) (initBook b) z (fun _ => none) p).events =
      (run direct c right r (project (initial d)) (initBook d) z (fun _ => none) q).events) :
    (run tagged c left r (initial b) (initBook b) z (fun _ => none) p).replies =
    (run tagged c right r (initial d) (initBook d) z (fun _ => none) q).replies := by
  rw [(from_genesis b c hl r z p).2, (from_genesis d c hr r z q).2, same]

end
end Perc20.PrivateTransfer.Session
