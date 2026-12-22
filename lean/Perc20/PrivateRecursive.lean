import Perc20.PrivateLog

namespace Perc20.PrivateTransfer.PrivateLog

open Refinement

variable {n : Nat}

/-- Semantics of an opened prefix proof, after binding the family, directory,
    payer, replay digest and boundary openings. The base has one full block.
    Each step consumes exactly one prior certificate and one full block. -/
inductive Certified (b : Member n → Nat) (name : Label n) (i : Member n)
    (claim : Payment n → Nat) (w : Nat) :
    Nat → List (Payment n) → Cursor → Prop where
  | base {xs} : 0 < w → xs.length = w →
      Certified b name i claim w 1 xs (scan b name i claim xs)
  | extend {k xs c} (ys : List (Payment n)) :
      Certified b name i claim w k xs c → ys.length = w →
      Certified b name i claim w (k+1) (xs ++ ys) (ys.foldl (step name i claim) c)

variable {b : Member n → Nat} {name : Label n} {i : Member n}
  {claim : Payment n → Nat} {w k : Nat} {xs ys : List (Payment n)} {c : Cursor}

theorem certified_prefix (cert : Certified b name i claim w k xs c) :
    0 < w ∧ 0 < k ∧ xs.length = k*w ∧ c = scan b name i claim xs := by
  induction cert with
  | base pos len => exact ⟨pos, Nat.zero_lt_one, by simpa, rfl⟩
  | extend ys _ len ih =>
    obtain ⟨pos, _, width, exactCursor⟩ := ih
    exact ⟨pos, Nat.succ_pos _, by simp [width, len, Nat.succ_mul],
      by simp [exactCursor, scan, List.foldl_append]⟩

/-- Finalizing a fresh or cached prefix gives the same cursor as a complete
    scan of the same openings. No assumption about credit completeness. -/
theorem resume (cert : Certified b name i claim w k xs c) (ys : List (Payment n)) :
    ys.foldl (step name i claim) c = scan b name i claim (xs ++ ys) := by
  simp [((certified_prefix cert).2.2.2), scan, List.foldl_append]

theorem final_shape (cert : Certified b name i claim w k xs c)
    (live : 0 < ys.length) (fits : ys.length ≤ w) :
    k*w < (xs ++ ys).length ∧ (xs ++ ys).length ≤ (k+1)*w := by
  rw [List.length_append, (certified_prefix cert).2.2.1, Nat.succ_mul]
  omega

theorem final_bound {s : Ledger n} (cert : Certified b name i claim w k xs c)
    (unique : Function.Injective name) (history : History b (xs ++ ys) s)
    (bounded : ∀ p ∈ xs ++ ys, claim p ≤ incoming i p) :
    let endCursor := ys.foldl (step name i claim) c
    endCursor.version = s.live.version i ∧ endCursor.balance ≤ s.live.funds i := by
  rw [resume cert]
  exact scan_bound unique history bounded

theorem final_funded {p : Payment n} {s current : Ledger n}
    (cert : Certified b name p.payer claim w k xs c)
    (unique : Function.Injective name) (history : History b (xs ++ ys) s)
    (bounded : ∀ q ∈ xs ++ ys, claim q ≤ incoming p.payer q)
    (within : p.amount ≤ (ys.foldl (step name p.payer claim) c).balance)
    (anchor : p.anchor = s.live) (known : current.known p.anchor)
    (other : p.payer ≠ p.payee) (inv : Valid current)
    (fresh : ¬current.spent p.payer (ys.foldl (step name p.payer claim) c).version) :
    Eligible current p ∧ p.amount ≤ current.live.funds p.payer := by
  rw [resume cert] at within fresh
  exact from_prefix unique history bounded within anchor known other inv fresh

end Perc20.PrivateTransfer.PrivateLog
