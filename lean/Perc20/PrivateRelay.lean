import Perc20.PrivateRefinement

namespace Perc20.PrivateTransfer.Refinement.Relay

/- One fixed registry. A renderer is an arbitrary *public* state machine,
including a fixed random tape. Metadata can encode the selected width,
indices, reference and disclosed changes. Only an opaque label crosses the
interface. Its consistency across all widths is an explicit hypothesis. -/
open Classical
noncomputable section

variable {n : Nat} {α β σ : Type}

structure Renderer (α β σ : Type) where
  issue : σ → Nat → Nat → α → σ × β
  receipt : σ → Nat → Option β → Bool → σ × β

inductive Event (α : Type) where
  | issue (handle label : Nat) (metadata : α)
  | deliver (handle : Nat)

inductive Plan (n : Nat) (α β : Type) where
  | stop
  | offer (handle : Nat) (p : Payment n) (metadata : α) (next : Option β → Plan n α β)
  | send (handle : Nat) (next : β → Plan n α β)

abbrev Cache (κ β : Type) := Nat → Option (κ × β)

def store {κ : Type} (q : Cache κ β) (i : Nat) (k : κ) (packet : β) : Cache κ β :=
  fun j => if j = i then some (k, packet) else q j

/-- Public execution has no payment, ledger, secret key or private decision input.
It consumes new events as they arrive. Delivery never evicts the cached packet. -/
def simulate (r : Renderer α β σ) (z : σ) (q : Cache Nat β) (seen : List Nat) :
    List (Event α) → List β
  | [] => []
  | .issue i t a :: tail =>
    let out := r.issue z i t a
    out.2 :: simulate r out.1 (store q i t out.2) seen tail
  | .deliver i :: tail =>
    let ok := decide (∃ t b, q i = some (t,b) ∧ t ∉ seen)
    let out := r.receipt z i ((q i).map Prod.snd) ok
    let used := match q i with
      | none => seen
      | some (t,_) => if ok then t :: seen else seen
    out.2 :: simulate r out.1 q used tail

/-- The caller may impose stronger admission checks, including the positive
amount rule. The more general predicate also covers a cancellation. -/
def preparedAt (s : Ledger n) (p : Payment n) :=
  s.known p.anchor ∧ p.payer ≠ p.payee ∧ p.amount ≤ p.anchor.funds p.payer

def current (s : Ledger n) (p : Payment n) :=
  p.anchor.version p.payer = s.live.version p.payer ∧ p.amount ≤ s.live.funds p.payer

def prepend (e : Event α) (b : β) (tail : List (Event α) × List β) :=
  (e :: tail.1, b :: tail.2)

/-- Private execution branches on rendered outputs. The spent field here
is ghost state. Its delivery guard uses only the live version and funds. -/
def interact (name : Label n) (r : Renderer α β σ) (s : Ledger n) (z : σ)
    (q : Cache (Payment n) β) : Plan n α β → List (Event α) × List β
  | .stop => ([],[])
  | .offer i p a next =>
    if q i = none ∧ preparedAt s p then
      let out := r.issue z i (name (tag p)) a
      prepend (.issue i (name (tag p)) a) out.2
        (interact name r s out.1 (store q i p out.2) (next (some out.2)))
    else interact name r s z q (next none)
  | .send i next =>
    let ok := decide (∃ p b, q i = some (p,b) ∧ current s p)
    let out := r.receipt z i ((q i).map Prod.snd) ok
    let after := match q i with
      | none => s
      | some (p,_) => if ok then settle s p else s
    prepend (.deliver i) out.2 (interact name r after out.1 q (next out.2))

def ready (s : Ledger n) (q : Cache (Payment n) β) :=
  ∀ i p b, q i = some (p,b) → preparedAt s p

def erase (name : Label n) (q : Cache (Payment n) β) : Cache Nat β :=
  fun i => (q i).map fun (p,b) => (name (tag p),b)

theorem erase_store (name : Label n) (q : Cache (Payment n) β) (i : Nat)
    (p : Payment n) (b : β) :
    erase name (store q i p b) = store (erase name q) i (name (tag p)) b := by
  funext j
  by_cases h : j = i <;> simp [erase, store, h]

theorem decision {s : Ledger n} {name : Label n} {seen : List Nat} {p : Payment n}
    (inv : Valid s) (agree : Matches s name seen) (pre : preparedAt s p) :
    current s p ↔ name (tag p) ∉ seen := by
  unfold tag
  rw [← agree]
  constructor
  · intro now old
    exact (Nat.ne_of_lt ((inv.tags _ _).mp old)) now.1
  · intro fresh
    exact eligible_funded inv ⟨pre.1, pre.2.1, pre.2.2, fresh⟩

theorem adaptive {s : Ledger n} {q : Cache (Payment n) β} {name : Label n} {seen : List Nat}
    (unique : Function.Injective name) (inv : Valid s) (valid : ready s q)
    (agree : Matches s name seen) (r : Renderer α β σ) (z : σ) (tree : Plan n α β) :
    (interact name r s z q tree).2 =
      simulate r z (erase name q) seen (interact name r s z q tree).1 := by
  induction tree generalizing s q seen z with
  | stop => rfl
  | offer i p a next ih =>
    by_cases h : q i = none ∧ preparedAt s p
    · have added (b : β) : ready s (store q i p b) := by
        intro j u c eq
        by_cases e : j = i
        · simp [store,e] at eq
          exact eq.1 ▸ h.2
        · exact valid j u c (by simpa [store,e] using eq)
      simp only [interact, ite_eq_left h, prepend, simulate, ← erase_store]
      exact congrArg (List.cons _) (ih _ inv (added _) agree _)
    · simp only [interact, ite_eq_right h]
      exact ih none inv valid agree z
  | send i next ih =>
    cases e : q i with
    | none =>
      have empty : erase name q i = none := by simp [erase,e]
      simp [interact, prepend, simulate, e, empty, ih _ inv valid agree]
    | some item =>
      obtain ⟨p,b⟩ := item
      have hit : erase name q i = some (name (tag p), b) := by simp [erase,e]
      have pre := valid i p b e
      have eq := decision inv agree pre
      by_cases ok : current s p
      · have fresh := eq.mp ok
        have yes : Eligible s p := ⟨pre.1,pre.2.1,pre.2.2,mt (agree _ _).mp fresh⟩
        have kept : ready (settle s p) q := by
          intro j u c stored
          have old := valid j u c stored
          exact ⟨Or.inl old.1, old.2⟩
        have used : Matches (settle s p) name (name (tag p) :: seen) := by
          intro j d
          simp only [settle, List.mem_cons, tag, unique.eq_iff, Prod.mk.injEq, agree j d]
          exact or_comm
        simp [interact, prepend, simulate, e, hit, ok, fresh,
          ih _ (eligible_preserve inv yes) kept used]
      · have spent : name (tag p) ∈ seen := by
          exact Classical.byContradiction fun missing => ok (eq.mpr missing)
        simp [interact, prepend, simulate, e, hit, ok, spent, ih _ inv valid agree]

theorem from_genesis (funds : Member n → Nat) {name : Label n} (unique : Function.Injective name)
    (r : Renderer α β σ) (z : σ) (tree : Plan n α β) :
    let transcript := interact name r (initial funds) z (fun _ => none) tree
    transcript.2 = simulate r z (fun _ => none) [] transcript.1 :=
  adaptive unique (initial_valid funds) (by intro i p b h; cases h)
    (by intro i v; simp [initial]) r z tree

end
end Perc20.PrivateTransfer.Refinement.Relay
