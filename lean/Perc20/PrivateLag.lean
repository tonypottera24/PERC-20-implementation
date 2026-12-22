import Perc20.PrivateDeferred

namespace Perc20.PrivateTransfer.PrivateLog.Lag

/- The head of the proving window is a processed height, not the offset
   of its last certificate. Nat subtraction truncates at genesis. -/
open PrivateLog.Stream PrivateLog.Deferred Refinement

def target (a h w : Nat) (limit : Option Nat) : Nat :=
  match limit with
  | none => a
  | some L => max a (h - L * w)

theorem range {a h : Nat} (le : a ≤ h) (w : Nat) (limit : Option Nat) :
    a ≤ target a h w limit ∧ target a h w limit ≤ h := by
  cases limit <;> simp [target] <;> omega

theorem height_gap (a h w L : Nat) :
    h - target a h w (some L) = min (h - a) (L*w) := by
  simp only [target]
  omega

theorem shift (h w L : Nat) :
    certifications (h - L*w) w = certifications h w - L := by
  unfold certifications
  rw [Nat.sub_right_comm h, Nat.mul_comm L w, Nat.sub_mul_div, Nat.sub_right_comm]

theorem proof_gap (a h w L : Nat) :
    certifications h w - certifications (target a h w (some L)) w =
    min (certifications h w - certifications a w) L := by
  have mono {x y : Nat} (le : x ≤ y) : certifications x w ≤ certifications y w :=
    Nat.sub_le_sub_right (Nat.div_le_div_right (Nat.sub_le_sub_right le 1)) 1
  simp only [target]
  have eq := shift h w L
  by_cases early : a ≤ h - L*w
  · rw [show max a (h - L*w) = h - L*w by omega, eq]
    have m := mono early
    omega
  · rw [show max a (h - L*w) = a by omega]
    have m := mono (show h - L*w ≤ a by omega)
    omega

variable {n w : Nat} {b : Member n → Nat} {name : Label n}
  {i : Member n} {claim : Payment n → Nat} {xs ys rest : List (Payment n)}
  {s : Saved n} {c : Cursor} {batches : List (List (Payment n))}

/-- Process only the first part of the observed gap. Folding the remaining
    authentic events must still give the displayed cursor. Repeated refreshes
    can therefore use different limits or stop altogether. -/
theorem advance (pending : Pending b name i claim w xs ys s c)
    (cut : ys = batches.flatten ++ rest) (sizes : ∀ u ∈ batches, u.length ≤ w) :
    let next := batches.foldl (feed name i claim w) (recover name i claim s)
    Pending b name i claim w (xs ++ batches.flatten) rest next c ∧
    certifications xs.length w + rotations w s.recent.length batches =
      certifications (xs ++ batches.flatten).length w := by
  rw [recovered pending.1]
  have good := synchronized pending.1 batches sizes
  have eq := rotation_offset pending.1 batches sizes
  rw [exact_offset good, exact_offset pending.1, ← Nat.add_mul] at eq
  refine ⟨⟨good, ?_⟩,Nat.eq_of_mul_eq_mul_right pending.1.1 eq.symm⟩
  rw [displayed pending, cut, ← List.append_assoc, full_scan good]
  simp [scan,List.foldl_append]

/-- The bounds concern a completed maintenance step at one observed head.
    Count actual rotations of feed, excluding the fresh issuance proofs. -/
theorem maintained {L : Nat} {tail : List (List (Payment n))}
    (pending : Pending b name i claim w xs ys s c)
    (cut : ys = batches.flatten ++ tail.flatten)
    (atTarget : (xs ++ batches.flatten).length =
      target xs.length (xs ++ ys).length w (some L))
    (sizes : ∀ u ∈ batches, u.length ≤ w) (small : ∀ u ∈ tail, u.length ≤ w) :
    let next := batches.foldl (feed name i claim w) (recover name i claim s)
    let due := rotations w next.recent.length tail
    let cost := rotations w s.recent.length batches
    tail.flatten.length ≤ L*w ∧ due ≤ L ∧
    due = min (certifications (xs ++ ys).length w - certifications xs.length w) L ∧
    certifications xs.length w + cost + due = certifications (xs ++ ys).length w ∧
    (tail.foldl (feed name i claim w) (recover name i claim next)).current = c := by
  obtain ⟨partialState, paid⟩ := advance pending cut sizes
  have done := work partialState (chunks := tail) rfl small
  have whole : xs ++ batches.flatten ++ tail.flatten = xs ++ ys := by
    rw [List.append_assoc, ← cut]
  rw [whole] at done
  have exactDebt := proof_gap xs.length (xs ++ ys).length w L
  have exactSize := height_gap xs.length (xs ++ ys).length w L
  rw [← atTarget] at exactDebt exactSize
  have len := congrArg List.length whole
  rw [List.length_append] at len
  refine ⟨?_,?_,?_,?_,(catch_up partialState (chunks := tail) rfl small).1⟩ <;> omega

/-- Any two valid maintenance histories for one account and claim rule
    produce the same authorization inputs after replay. They need not use
    the same batching, stride, saved height or schedule. -/
theorem same_authorization {w' : Nat} {s' : Saved n} {c' : Cursor}
    {zs ts : List (Payment n)} {more : List (List (Payment n))}
    (left : Pending b name i claim w xs ys s c)
    (right : Pending b name i claim w' zs ts s' c')
    (same : xs ++ ys = zs ++ ts)
    (first : batches.flatten = ys) (second : more.flatten = ts)
    (sizes : ∀ u ∈ batches, u.length ≤ w) (small : ∀ u ∈ more, u.length ≤ w') :
    let l := (batches.foldl (feed name i claim w) (recover name i claim s)).current
    let r := (more.foldl (feed name i claim w') (recover name i claim s')).current
    l = r ∧ name (i,l.version) = name (i,r.version) ∧
    ∀ v, (v ≤ l.balance ↔ v ≤ r.balance) := by
  have eq : c = c' := by rw [displayed left, displayed right, same]
  simp only [(catch_up left first sizes).1, (catch_up right second small).1, eq]
  simp


/-- A target can always be reached using a prefix of the pending suffix.
    The implementation groups this prefix into chunks of size at most w. -/
theorem split_target (xs ys : List (Payment n)) (w : Nat) (limit : Option Nat) :
    let a := xs.length
    let t := target a (xs ++ ys).length w limit
    ys = ys.take (t-a) ++ ys.drop (t-a) ∧
    (xs ++ ys.take (t-a)).length = t := by
  have interval := range (a := xs.length) (h := (xs ++ ys).length) (by simp) w limit
  refine ⟨(List.take_append_drop _ _).symm,?_⟩
  simp only [List.length_take, List.length_append] at *
  omega

/- A call includes the issuer's completed replay cursor as ghost data.
   The wallet checks affordability from that cursor. The ledger rejects
   spent versions. A cancellation has amount zero. -/
abbrev Call (n : Nat) := Payment n × Cursor

def Replayed (b : Member n → Nat) (name : Label n) (q : Call n) : Prop :=
  ∃ (anchor : Ledger n) (w : Nat) (xs ys : List (Payment n)) (s : Saved n)
    (c : Cursor) (batches : List (List (Payment n))),
    History b (xs ++ ys) anchor ∧ q.1.anchor = anchor.live ∧
    Pending b name q.1.payer (incoming q.1.payer) w xs ys s c ∧
    batches.flatten = ys ∧ (∀ u ∈ batches, u.length ≤ w) ∧
    q.2 = (batches.foldl (feed name q.1.payer (incoming q.1.payer) w)
      (recover name q.1.payer (incoming q.1.payer) s)).current

def accept (ledger : Ledger n) (q : Call n) : Prop :=
  ledger.known q.1.anchor ∧ q.1.payer ≠ q.1.payee ∧
  q.1.amount ≤ q.2.balance ∧ ¬ledger.spent q.1.payer q.2.version

theorem guard {q : Call n} (unique : Function.Injective name)
    (good : Replayed b name q) (ledger : Ledger n) :
    accept ledger q ↔ Eligible ledger q.1 := by
  obtain ⟨ref,_,_,_,_,_,bs,hist,anchor,paused,auth,sizes,eq⟩ := good
  have exactCursor := (eq.trans (catch_up paused (chunks := bs) auth sizes).1).trans
    (live_view paused unique hist)
  simp only [accept, Eligible, anchor, exactCursor]

open Classical in
noncomputable def run {α : Type} (req : α → Payment n) (test : Ledger n → α → Prop)
    (ledger : Ledger n) : List α → List Bool × Ledger n
  | [] => ([],ledger)
  | x :: more =>
    let rest := run req test (if test ledger x then settle ledger (req x) else ledger) more
    (decide (test ledger x) :: rest.1, rest.2)

theorem erase {qs : List (Call n)} (unique : Function.Injective name)
    (good : ∀ q ∈ qs, Replayed b name q) (ledger : Ledger n) :
    run Prod.fst accept ledger qs = run id Eligible ledger (qs.map Prod.fst) := by
  induction qs generalizing ledger with
  | nil => rfl
  | cons q qs ih =>
    have rest := ih (fun x hx => good x (by simp [hx]))
    have eq := guard unique (good q (by simp)) ledger
    by_cases ok : accept ledger q
    · simp [run, ok, eq.mp ok, rest]
    · simp [run, ok, mt eq.mpr ok, rest]

/-- For a fixed sequence of requests, different maintenance histories
    give the same decisions and ledger including known states and spent tags.
    Authentication, complete credit openings and successful replay are assumed. -/
theorem same_ledger {left right : List (Call n)} (unique : Function.Injective name)
    (okL : ∀ q ∈ left, Replayed b name q) (okR : ∀ q ∈ right, Replayed b name q)
    (same : left.map Prod.fst = right.map Prod.fst) (ledger : Ledger n) :
    run Prod.fst accept ledger left = run Prod.fst accept ledger right := by
  rw [erase unique okL, erase unique okR, same]

end Perc20.PrivateTransfer.PrivateLog.Lag
