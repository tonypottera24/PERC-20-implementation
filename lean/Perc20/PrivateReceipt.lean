import Perc20.PrivateRefinement

namespace Perc20.PrivateTransfer.Receipt

/- The client has just authenticated one finalized event in order.
   A nonpayer sees the decrypted group elements for its changes and live
   row. The numerical hint is untrusted. No inverse to encode is assumed. -/
variable {n : Nat} {Point : Type} [DecidableEq Point]

structure Opening where
  balance : Nat
  counter : Nat
  deriving DecidableEq

private theorem pair_eq {b c v w : Nat} (funds : b = c) (counter : v = w) :
    Opening.mk b v = Opening.mk c w := by rw [funds, counter]

structure Evidence (Point : Type) where
  credit : Point
  step : Point
  balance : Point
  counter : Point

def view (s : Ledger n) (i : Member n) : Opening := ⟨s.live.funds i, s.live.version i⟩

def credit (p : Payment n) (i : Member n) : Nat := if i = p.payee then p.amount else 0

def evidence (encode : Nat → Point) (s : Ledger n) (p : Payment n) (i : Member n) :
    Evidence Point :=
  let after := view (settle s p) i
  ⟨encode (credit p i), encode 0, encode after.balance, encode after.counter⟩

def Bounded (a : Opening) : Prop := a.balance < 2^64 ∧ a.counter < 2^64

def Faithful (encode : Nat → Point) : Prop :=
  ∀ x y, x < 2^64 → y < 2^64 → encode x = encode y → x = y

/-- The wallet computes a candidate from its own prior and one message.
    A missing message, overflow or mismatch does not advance the cursor. -/
def receive? (encode : Nat → Point) (old : Opening) (ev : Evidence Point) :
    Option Nat → Option Opening
  | none => none
  | some v =>
    let b := old.balance + v
    if b < 2^64 ∧ old.counter < 2^64 ∧ encode v = ev.credit ∧ encode 0 = ev.step ∧
        encode b = ev.balance ∧ encode old.counter = ev.counter then
      some ⟨b, old.counter⟩
    else none

theorem nonpayer {s : Ledger n} {p : Payment n} {i : Member n} (other : i ≠ p.payer) :
    view (settle s p) i = ⟨(view s i).balance + credit p i, (view s i).counter⟩ := by
  simp [view, settle, advance, other, credit]
  split <;> simp_all

/-- Even a stale prior paired with a compensating wrong hint cannot pass. -/
theorem update_iff {encode : Nat → Point} (faithful : Faithful encode)
    {s : Ledger n} {p : Payment n} {i : Member n} (other : i ≠ p.payer)
    (fits : Bounded (view (settle s p) i)) (old result : Opening) (hint : Option Nat) :
    receive? encode old (evidence encode s p i) hint = some result ↔
      old = view s i ∧ hint = some (credit p i) ∧ result = view (settle s p) i := by
  cases hint with
  | none => simp [receive?]
  | some v =>
    have step := nonpayer (s := s) other
    rw [step] at fits
    simp only [Bounded] at fits
    simp only [receive?, evidence, step, Option.some.injEq]
    constructor
    · split
      · rintro h
        rename_i test
        obtain ⟨hb, hd, hv, _, hbal, hver⟩ := test
        have right := faithful v (credit p i) (by omega) (by omega) hv
        have after := faithful _ _ hb fits.1 hbal
        have same := faithful _ _ hd fits.2 hver
        have prior : old = view s i := by
          have funds : old.balance = (view s i).balance := by omega
          exact pair_eq funds same
        exact ⟨prior, right, (Option.some.inj h).symm.trans (pair_eq after same)⟩
      · simp
    · rintro ⟨rfl, rfl, rfl⟩
      simp [fits.1, fits.2]

/-- Process a stream of confirmed observations. No further event is
    processed while a previous observation is unresolved. -/
def replay (encode : Nat → Point) (old : Opening) :
    List (Evidence Point × Option Nat) → Option Opening
  | [] => some old
  | (ev, hint) :: rest =>
      (receive? encode old ev hint).bind fun next => replay encode next rest

def stream (encode : Nat → Point) (i : Member n) (s : Ledger n) :
    List (Payment n) → List (Evidence Point × Option Nat)
  | [] => []
  | p :: ps => (evidence encode s p i, some (credit p i)) :: stream encode i (settle s p) ps

/-- Between two debits, any number of credits or cover updates can be
    processed using just the local opening and the next verified notice.
    Unselected rows correspond to identity changes in this full-ledger view. -/
theorem synchronized {encode : Nat → Point} (faithful : Faithful encode)
    {b : Member n → Nat} {s t : Ledger n} {ps : List (Payment n)} {i : Member n}
    (supply : total (initial b).live < 2^64) (reach : Reachable b s)
    (room : s.live.version i < 2^64) (trace : Runs s ps t)
    (others : ∀ p ∈ ps, i ≠ p.payer) :
    replay encode (view s i) (stream encode i s ps) = some (view t i) := by
  induction trace with
  | nil => rfl
  | @cons s p ps t ok _ ih =>
    have other := others p (by simp)
    have next := Reachable.step reach ok
    have same : (settle s p).live.version i < 2^64 := by
      simpa [settle, advance, other] using room
    have bound : Bounded (view (settle s p) i) := ⟨balance_fits next supply i, same⟩
    have update := (update_iff faithful other bound (view s i) (view (settle s p) i)
      (some (credit p i))).mpr ⟨rfl, rfl, rfl⟩
    simp only [stream, replay, update, Option.bind_some]
    exact ih next same (fun q h => others q (by simp [h]))

/-- The new witness passes the abstract historical authorization rule, including
    the two finite bounds. The next target and amount are chosen locally. -/
theorem forward {encode : Nat → Point} (faithful : Faithful encode)
    {b : Member n → Nat} {s : Ledger n} {p : Payment n} {j : Member n}
    (reach : Reachable b s) (supply : total (initial b).live < 2^64) (ok : Accepts s p)
    (room : s.live.version p.payee + 1 < 2^64)
    {x : Nat} (distinct : p.payee ≠ j) (positive : 0 < x)
    (affordable : x ≤ s.live.funds p.payee + p.amount) :
    receive? encode (view s p.payee) (evidence encode s p p.payee) (some p.amount) =
        some (view (settle s p) p.payee) ∧
    Refinement.allow (settle s p) ⟨(settle s p).live, p.payee, j, x⟩ := by
  have other := Ne.symm ok.2.1
  have fits := balance_fits (.step reach ok) supply p.payee
  have counter : (settle s p).live.version p.payee = s.live.version p.payee := by
    simp [settle, advance, other]
  have enough : x ≤ (settle s p).live.funds p.payee := by
    simpa [settle, advance, other] using affordable
  have next := next_payment (reachable_safe reach).1 ok p.payee j distinct x positive enough
  have bound : Bounded (view (settle s p) p.payee) := ⟨fits, by simp only [view, counter]; omega⟩
  refine ⟨(update_iff faithful other bound _ _ _).mpr (by simp [credit]), ?_⟩
  exact ⟨⟨next.1, distinct, positive, enough, fits, by simp only [counter]; exact room⟩,
    next.2.2.2.2⟩

end Perc20.PrivateTransfer.Receipt
