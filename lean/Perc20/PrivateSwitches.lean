import Perc20.PrivateSession

namespace Perc20.PrivateTransfer.Session
open Overlap
noncomputable section

variable {n : Nat}

/- Count positions whose cleartext changes in the two encryption games.
   The sign of a debit does not affect whether its value is zero. -/
def notices (c : Policy n) (p : Payment n) (i : Member n) : Nat :=
  if c.passive i then 0 else if Receipt.credit p i = 0 then 0 else 1

def changes (c : Policy n) (p : Payment n) (i : Member n) : Nat :=
  if c.passive i then 0 else
    (if (if i = p.payer then p.amount else Receipt.credit p i) = 0 then 0 else 1) +
    (if i = p.payer then 1 else 0)

def cost (f : Policy n → Payment n → Member n → Nat) (c : Policy n) (r : Request n) :=
  ((Wallet.indices r).map (f c (lift r))).sum

private theorem once (xs : List (Member n)) (nd : xs.Nodup) (i : Member n) (a : Nat) :
    (xs.map (fun j => if j = i then a else 0)).sum = if i ∈ xs then a else 0 := by
  induction xs with
  | nil => simp
  | cons j tail ih =>
    obtain ⟨absent,rest⟩ := List.nodup_cons.mp nd
    by_cases same : j = i
    · subst j
      simp [ih rest,absent]
    · simp [ih rest,same,Ne.symm same]

private theorem distinct (r : Request n) : (Wallet.indices r).Nodup :=
  (List.nodup_finRange r.width).map r.atId (fun i j neq eq => neq (r.unique i j eq))

theorem notice_cost (c : Policy n) (r : Request n) :
    cost notices c r =
      if c.passive (lift r).payee then 0 else if r.value = 0 then 0 else 1 := by
  have f : notices c (lift r) = fun i => if i = (lift r).payee then
      (if c.passive (lift r).payee then 0 else if r.value = 0 then 0 else 1) else 0 := by
    funext i
    by_cases same : i = (lift r).payee
    · subst i; simp [notices,Receipt.credit,lift]; split <;> simp_all
    · simp [notices,Receipt.credit,same]
  have mem : (lift r).payee ∈ Wallet.indices r :=
    List.mem_map.mpr ⟨r.receiver, List.mem_finRange _, rfl⟩
  simp only [cost, f, once _ (distinct r), mem, ↓reduceIte]

private theorem add_sum (xs : List (Member n)) (f g : Member n → Nat) :
    (xs.map fun i => f i + g i).sum = (xs.map f).sum + (xs.map g).sum := by
  induction xs with
  | nil => simp
  | cons j tail ih =>
    simp only [List.map_cons,List.sum_cons,ih]
    omega

def debitCost (r : Request n) (i : Member n) :=
  if i = (lift r).payer then (if r.value = 0 then 1 else 2) else 0

theorem change_cost {c : Policy n} {r : Request n}
    (roles : (lift r).payer ≠ (lift r).payee) (active : c.passive (lift r).payer = false) :
    cost changes c r = cost notices c r + (if r.value = 0 then 1 else 2) := by
  have f : changes c (lift r) = fun i => notices c (lift r) i + debitCost r i := by
    funext i
    by_cases sender : i = (lift r).payer
    · subst i
      simp only [changes,notices,debitCost,active,Receipt.credit,roles,↓reduceIte]
      change (if r.value = 0 then 0 else 1) + 1 = 0 + (if r.value = 0 then 1 else 2)
      split <;> rfl
    · simp [changes,notices,debitCost,sender]
  have mem : (lift r).payer ∈ Wallet.indices r :=
    List.mem_map.mpr ⟨r.sender, List.mem_finRange _, rfl⟩
  unfold cost
  rw [f, add_sum]
  unfold debitCost
  rw [once _ (distinct r), ite_eq_left mem]

theorem budget (c : Policy n) (issued : List (Request n))
    (admitted : ∀ r ∈ issued, ∃ u book a, authorized c u book a r) :
    (issued.map (cost notices c)).sum ≤ issued.length ∧
    (issued.map (cost changes c)).sum ≤ 3 * issued.length := by
  induction issued with
  | nil => simp
  | cons r tail ih =>
    obtain ⟨_,_,_,_,_,_,_,roles,active,_⟩ := admitted r (by simp)
    have prev := ih (fun p hp => admitted p (by simp [hp]))
    simp only [List.map_cons, List.sum_cons, List.length_cons,
      change_cost roles active, notice_cost]
    split <;> split <;> omega

end
end Perc20.PrivateTransfer.Session
