import Perc20.PrivateRecursive

namespace Perc20.PrivateTransfer.PrivateLog.Stream

open Refinement

/- Authenticated checkpoints expose an abstract cursor at the committed
   prefix. The old payments below are ghost data, absent from the wallet.
   All folds for a given history use the same credit choices. -/
variable {n : Nat}

structure Saved (n : Nat) where
  offset : Nat
  boundary : Cursor
  recent : List (Payment n)
  current : Cursor

def start (b : Member n → Nat) (i : Member n) : Saved n :=
  ⟨0, ⟨b i,0⟩, [], ⟨b i,0⟩⟩

def Covers (b : Member n → Nat) (name : Label n) (i : Member n)
    (claim : Payment n → Nat) (w : Nat) (xs : List (Payment n)) (s : Saved n) : Prop :=
  (xs = [] ∧ s.boundary = ⟨b i,0⟩) ∨
  ∃ k, Certified b name i claim w k xs s.boundary

def Consistent (b : Member n → Nat) (name : Label n) (i : Member n)
    (claim : Payment n → Nat) (w : Nat) (xs : List (Payment n)) (s : Saved n) : Prop :=
  0 < w ∧ s.recent.length ≤ w+w ∧ (s.offset = 0 ∨ w < s.recent.length) ∧
  s.current = s.recent.foldl (step name i claim) s.boundary ∧
  ∃ old, xs = old ++ s.recent ∧ s.offset = old.length ∧ Covers b name i claim w old s

def recover (name : Label n) (i : Member n) (claim : Payment n → Nat) (s : Saved n) : Saved n :=
  {s with current := s.recent.foldl (step name i claim) s.boundary}

/-- The live cursor folds only the new batch. When it would leave too
    many records, certify the oldest complete block and shift the boundary. -/
def feed (name : Label n) (i : Member n) (claim : Payment n → Nat)
    (w : Nat) (s : Saved n) (ys : List (Payment n)) : Saved n :=
  let next := ys.foldl (step name i claim) s.current
  if w+w < s.recent.length + ys.length then
    ⟨s.offset + w, (s.recent.take w).foldl (step name i claim) s.boundary,
      s.recent.drop w ++ ys, next⟩
  else
    ⟨s.offset, s.boundary, s.recent ++ ys, next⟩

variable {b : Member n → Nat} {name : Label n} {i : Member n} {claim : Payment n → Nat}
  {w : Nat} {xs ys : List (Payment n)} {s : Saved n}

theorem genesis (positive : 0 < w) : Consistent b name i claim w [] (start b i) := by
  exact ⟨positive, Nat.zero_le _, Or.inl rfl, rfl, [], rfl, rfl, Or.inl ⟨rfl,rfl⟩⟩

theorem recovered (h : Consistent b name i claim w xs s) :
    recover name i claim s = s := by
  simp [recover, ← h.2.2.2.1]

theorem full_scan (h : Consistent b name i claim w xs s) :
    s.current = scan b name i claim xs := by
  obtain ⟨_, _, _, now, old, rfl, _, proof⟩ := h
  rw [now]
  rcases proof with ⟨rfl,initial⟩ | ⟨_,cert⟩
  · simp [initial,scan]
  · exact resume cert _

theorem feed_preserves (h : Consistent b name i claim w xs s) (size : ys.length ≤ w) :
    Consistent b name i claim w (xs ++ ys) (feed name i claim w s ys) := by
  obtain ⟨pos, bound, shape, active, old, rfl, off, proof⟩ := h
  have splitRows := List.take_append_drop w s.recent
  unfold feed
  split
  · rename_i rotate
    have len : (s.recent.take w).length = w := by rw [List.length_take]; omega
    refine ⟨pos, ?_, Or.inr ?_, ?_, old ++ s.recent.take w, ?_, ?_, ?_⟩
    · simp only [List.length_append, List.length_drop]; omega
    · simp only [List.length_append, List.length_drop]; omega
    · simp only [List.foldl_append, active]
      have cut := congrArg (fun rows : List (Payment n) =>
        rows.foldl (step name i claim) s.boundary) splitRows
      simp only [List.foldl_append] at cut
      rw [cut]
    · simp only [List.append_assoc]
      rw [← List.append_assoc (s.recent.take w),splitRows]
    · simp [off,len]
    · right
      rcases proof with ⟨rfl,initial⟩ | ⟨k,cert⟩
      · refine ⟨1, ?_⟩
        simp only [List.nil_append, initial]
        exact Certified.base pos len
      · exact ⟨k+1, Certified.extend _ cert len⟩
  · rename_i fits
    refine ⟨pos, ?_, ?_, ?_, old, ?_, off, proof⟩
    · simp only [List.length_append]; omega
    · simp only [List.length_append]; omega
    · simp [List.foldl_append,active]
    · simp [List.append_assoc]

theorem synchronized (h : Consistent b name i claim w xs s)
    (batches : List (List (Payment n))) (sizes : ∀ l ∈ batches, l.length ≤ w) :
    Consistent b name i claim w (xs ++ batches.flatten)
      (batches.foldl (feed name i claim w) s) := by
  induction batches generalizing xs s with
  | nil => simpa
  | cons y ys ih =>
    simp only [List.foldl_cons, List.flatten_cons, ← List.append_assoc]
    exact ih (feed_preserves h (sizes y (by simp))) (fun l hl => sizes l (by simp [hl]))

theorem after_restart (h : Consistent b name i claim w xs s)
    (batches : List (List (Payment n))) (sizes : ∀ l ∈ batches, l.length ≤ w) :
    let final := batches.foldl (feed name i claim w) (recover name i claim s)
    final.current = scan b name i claim (xs ++ batches.flatten) ∧
    final.recent.length ≤ w + w := by
  rw [recovered h]
  have done := synchronized h batches sizes
  exact ⟨full_scan done, done.2.1⟩

/-- Exact number of discarded blocks as an interval, including genesis.
    The first checkpoint is created only at record 2*w+1. -/
theorem prefix_position (h : Consistent b name i claim w xs s) :
    ∃ k, s.offset = k*w ∧ xs.length = s.offset + s.recent.length ∧
      (k = 0 ∨ (k+1)*w < xs.length) ∧ xs.length ≤ (k+2)*w := by
  obtain ⟨pos, bound, shape, _, old, rfl, off, proof⟩ := h
  rw [List.length_append]
  rcases proof with ⟨rfl,_⟩ | ⟨k,cert⟩
  · refine ⟨0, ?_, ?_, Or.inl rfl, ?_⟩ <;> simp at * <;> omega
  · obtain ⟨_, hk, hw, _⟩ := certified_prefix cert
    have product : 0 < k*w := Nat.mul_pos hk pos
    refine ⟨k, off.trans hw, by rw [off], Or.inr ?_, ?_⟩
    · rw [Nat.succ_mul]; omega
    · rw [Nat.succ_mul,Nat.succ_mul]; omega

/-- Natural subtraction truncates at zero. Count checkpoint constructions,
    excluding temporary proofs used when issuing a payment. -/
def certifications (height width : Nat) := (height - 1) / width - 1

theorem exact_offset (h : Consistent b name i claim w xs s) :
    s.offset = certifications xs.length w * w := by
  obtain ⟨k, off, _, lo, hi⟩ := prefix_position h
  have pos := h.1
  unfold certifications
  rcases lo with rfl | lo
  · have small : (xs.length - 1) / w < 2 :=
      (Nat.div_lt_iff_lt_mul h.1).mpr (by simp only [Nat.zero_add] at hi; omega)
    rw [show (xs.length - 1) / w - 1 = 0 by omega, off]
  · have blocks : (xs.length - 1) / w = k + 1 :=
      Nat.div_eq_of_lt_le (by omega) (by change xs.length - 1 < (k+2)*w; omega)
    rw [blocks, Nat.add_sub_cancel, off]

/-- Number of times the streaming algorithm rotates the retained window. -/
def rotations (w r : Nat) : List (List (Payment n)) → Nat
  | [] => 0
  | batch :: rest =>
    if w+w < r + batch.length then 1 + rotations w (r - w + batch.length) rest
    else rotations w (r + batch.length) rest

theorem rotation_offset (h : Consistent b name i claim w xs s)
    (batches : List (List (Payment n))) (sizes : ∀ l ∈ batches, l.length ≤ w) :
    (batches.foldl (feed name i claim w) s).offset =
      s.offset + rotations w s.recent.length batches * w := by
  induction batches generalizing xs s with
  | nil => simp [rotations]
  | cons y ys ih =>
    rw [List.foldl_cons, ih (feed_preserves h (sizes y (by simp)))
      (fun l mem => sizes l (by simp [mem]))]
    by_cases cut : w+w < s.recent.length + y.length
    · simp [feed,rotations,cut,Nat.add_mul,Nat.add_assoc]
    · simp [feed,rotations,cut]

theorem total_rotations (b : Member n → Nat) (name : Label n) (i : Member n)
    (claim : Payment n → Nat) (pos : 0 < w)
    (batches : List (List (Payment n))) (sizes : ∀ l ∈ batches, l.length ≤ w) :
    rotations w 0 batches = certifications batches.flatten.length w := by
  have init := genesis (b := b) (i := i) (name := name) (claim := claim) pos
  have eq := exact_offset (synchronized init batches sizes)
  rw [rotation_offset init batches sizes] at eq
  apply Nat.eq_of_mul_eq_mul_right pos
  simpa [start] using eq

theorem restored_ledger {ledger : Ledger n}
    (h : Consistent b name i (incoming i) w xs s)
    (unique : Function.Injective name) (hist : History b xs ledger) :
    (recover name i (incoming i) s).current =
      ⟨ledger.live.funds i, ledger.live.version i⟩ := by
  rw [recovered h, full_scan h, exact_scan unique hist]

theorem restored_bound {ledger : Ledger n}
    (h : Consistent b name i claim w xs s)
    (unique : Function.Injective name) (hist : History b xs ledger)
    (bounded : ∀ p ∈ xs, claim p ≤ incoming i p) :
    let c := (recover name i claim s).current
    c.version = ledger.live.version i ∧ c.balance ≤ ledger.live.funds i := by
  rw [recovered h, full_scan h]
  exact scan_bound unique hist bounded

end Perc20.PrivateTransfer.PrivateLog.Stream
