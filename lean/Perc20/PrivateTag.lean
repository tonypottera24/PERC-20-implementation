import Std

namespace Perc20.PrivateTransfer.TagOracle

/- Ideal random-function experiment for ONE key, after proof replacement.
A fixed random tape determines the adaptive tree. Public queries can be
made even before a version's tag has been issued. A hidden frame encodes
the exact domain, secret and version. No claim about a concrete hash. -/
variable {I Y : Type}

structure Frames (I : Type) where
  encode : Nat → I
  parse : I → Option Nat
  exactFrame : ∀ d, parse (encode d) = some d
  canonical : ∀ x d, parse x = some d → x = encode d

inductive Plan (I Y : Type) where
  | finish (answer : Bool)
  | publicQuery (x : I) (next : Y → Plan I Y)
  | tag (version : Nat) (next : Y → Plan I Y)

def run (oracle : I → Y) (tags : Nat → Y) : Plan I Y → Bool
  | .finish b => b
  | .publicQuery x next => run oracle tags (next (oracle x))
  | .tag d next => run oracle tags (next (tags d))

def hit (f : Frames I) (oracle : I → Y) (tags : Nat → Y) : Plan I Y → Bool
  | .finish _ => false
  | .publicQuery x next => (f.parse x).isSome || hit f oracle tags (next (oracle x))
  | .tag d next => hit f oracle tags (next (tags d))

/-- Splice an independent tag table into a public table at the hidden frames.
In the ideal random-function model the entries are independent uniform draws. -/
def splice (f : Frames I) (oracle : I → Y) (tags : Nat → Y) (x : I) : Y :=
  match f.parse x with
  | none => oracle x
  | some d => tags d

theorem injective (f : Frames I) : Function.Injective f.encode := by
  intro i j eq
  exact Option.some.inj ((f.exactFrame i).symm.trans ((congrArg f.parse eq).trans (f.exactFrame j)))

theorem agree (f : Frames I) (oracle : I → Y) (tags : Nat → Y) (tree : Plan I Y)
    (noHit : hit f oracle tags tree = false) :
    run (splice f oracle tags) (fun d => splice f oracle tags (f.encode d)) tree =
    run oracle tags tree := by
  have key : (fun d => splice f oracle tags (f.encode d)) = tags := by
    funext d
    simp [splice, f.exactFrame]
  rw [key]
  induction tree with
  | finish => rfl
  | tag d next ih => exact ih _ noHit
  | publicQuery x next ih =>
    cases eq : f.parse x with
    | some d => simp [hit, eq] at noHit
    | none =>
      have same : splice f oracle tags x = oracle x := by simp [splice, eq]
      rw [run, run, same]
      exact ih _ (by simpa [hit, eq] using noHit)

/-- Count distinguishing outcomes over any finite list of coupled tapes,
allowing repetitions for multiplicities. Dividing by a common positive
sample count gives the corresponding bound for uniform samples. -/
structure Tape (I Y : Type) where
  frames : Frames I
  oracle : I → Y
  tags : Nat → Y
  tree : Plan I Y

def joint (t : Tape I Y) : Bool :=
  let o := splice t.frames t.oracle t.tags
  run o (fun d => o (t.frames.encode d)) t.tree

def separate (t : Tape I Y) : Bool := run t.oracle t.tags t.tree

def overlap (t : Tape I Y) : Bool := hit t.frames t.oracle t.tags t.tree

theorem count_bound (ts : List (Tape I Y)) :
    ts.countP joint ≤ ts.countP separate + ts.countP overlap ∧
    ts.countP separate ≤ ts.countP joint + ts.countP overlap := by
  induction ts with
  | nil => simp
  | cons t ts ih =>
    simp only [List.countP_cons]
    cases bad : overlap t with
    | true => simp only [↓reduceIte]; split <;> split <;> omega
    | false =>
      have eq : joint t = separate t := agree t.frames t.oracle t.tags t.tree bad
      rw [eq]
      split <;> omega

end Perc20.PrivateTransfer.TagOracle
