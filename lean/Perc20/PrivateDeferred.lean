import Perc20.PrivateIncremental

namespace Perc20.PrivateTransfer.PrivateLog.Deferred

/- The frozen wallet holds the usual bounded proving state. The displayed
   cursor follows new records without rotating that state. The suffix is
   ghost data fetched again from an authenticated source upon refresh. -/
open PrivateLog.Stream Refinement

variable {n w : Nat} {b : Member n → Nat} {name : Label n}
  {i : Member n} {claim : Payment n → Nat} {xs ys : List (Payment n)}
  {s : Saved n} {c : Cursor} {chunks : List (List (Payment n))}

def Pending (b : Member n → Nat) (name : Label n) (i : Member n)
    (claim : Payment n → Nat) (w : Nat) (xs ys : List (Payment n))
    (s : Saved n) (c : Cursor) :=
  Consistent b name i claim w xs s ∧ c = ys.foldl (step name i claim) s.current

theorem freeze (h : Consistent b name i claim w xs s) :
    Pending b name i claim w xs [] s s.current := ⟨h,rfl⟩

theorem observe (h : Pending b name i claim w xs ys s c) (events : List (Payment n)) :
    Pending b name i claim w xs (ys ++ events) s (events.foldl (step name i claim) c) :=
  ⟨h.1, by rw [List.foldl_append, h.2]⟩

theorem displayed (h : Pending b name i claim w xs ys s c) :
    c = scan b name i claim (xs ++ ys) := by
  rw [h.2, full_scan h.1]
  simp [scan, List.foldl_append]

/-- Observation and replay may batch the identical suffix differently.
    The returned window can be frozen again, so this also covers background refresh. -/
theorem catch_up (h : Pending b name i claim w xs ys s c)
    (auth : chunks.flatten = ys) (sizes : ∀ l ∈ chunks, l.length ≤ w) :
    let fresh := chunks.foldl (feed name i claim w) (recover name i claim s)
    fresh.current = c ∧ Pending b name i claim w (xs ++ ys) [] fresh c ∧
      fresh.recent.length ≤ w + w := by
  subst ys
  rw [recovered h.1]
  have good := synchronized h.1 chunks sizes
  have eq := (full_scan good).trans (displayed h).symm
  exact ⟨eq, ⟨good,eq.symm⟩,good.2.1⟩

/-- Each deferred rotation is paid exactly once on successful catch-up.
    Only persistent certificates count here, never the per-payment proofs. -/
theorem work (h : Pending b name i claim w xs ys s c)
    (auth : chunks.flatten = ys) (sizes : ∀ l ∈ chunks, l.length ≤ w) :
    certifications xs.length w + rotations w s.recent.length chunks =
      certifications (xs ++ ys).length w := by
  subst ys
  have eq := rotation_offset h.1 chunks sizes
  rw [exact_offset (synchronized h.1 chunks sizes), exact_offset h.1, ← Nat.add_mul] at eq
  exact Nat.eq_of_mul_eq_mul_right h.1.1 eq.symm

theorem live_view {ledger : Ledger n}
    (h : Pending b name i (incoming i) w xs ys s c)
    (unique : Function.Injective name) (hist : History b (xs ++ ys) ledger) :
    c = ⟨ledger.live.funds i, ledger.live.version i⟩ :=
  (displayed h).trans (exact_scan unique hist i)

/-- Affordability is checked on the recovered window. A confirmed payment
    or cancellation excludes even a differently scheduled competing draft. -/
theorem issue {anchor live : Ledger n} {p : Payment n}
    (h : Pending b name p.payer claim w xs ys s c)
    (auth : chunks.flatten = ys) (sizes : ∀ l ∈ chunks, l.length ≤ w)
    (unique : Function.Injective name) (hist : History b (xs ++ ys) anchor)
    (bounded : ∀ r ∈ xs ++ ys, claim r ≤ incoming p.payer r)
    (within : p.amount ≤ c.balance) (atRef : p.anchor = anchor.live)
    (known : live.known p.anchor) (other : p.payer ≠ p.payee)
    (inv : Valid live) (fresh : ¬live.spent p.payer c.version) :
    let final := chunks.foldl (feed name p.payer claim w) (recover name p.payer claim s)
    final.current = c ∧ tag p = (p.payer,final.current.version) ∧
    Eligible live p ∧ p.amount ≤ live.live.funds p.payer ∧
    ∀ (later : Ledger n) (q : Payment n),
      Overlap.Wallet.Mixed (settle live p) later →
      tag q = (p.payer,final.current.version) → ¬Eligible later q := by
  have eq := (catch_up h auth sizes).1
  have sc := displayed h
  rw [sc] at within fresh
  have ok := from_prefix unique hist bounded within atRef known other inv fresh
  have version := (scan_bound (name := name) unique hist bounded).1
  have label : tag p = (p.payer,c.version) := by rw [tag,atRef,sc,version]
  simp only [eq, true_and]
  refine ⟨label,ok.1,ok.2,?_⟩
  intro later q run same
  exact Overlap.Wallet.first_wins inv ok.1 run (same.trans label.symm)

end Perc20.PrivateTransfer.PrivateLog.Deferred
