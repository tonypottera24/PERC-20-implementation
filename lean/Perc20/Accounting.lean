import Perc20.Safety

namespace Perc20

/-- The transfer's authenticated amount does not change the sum of the two
integer balances, and the debit represented by natural subtraction is exact. -/
theorem transfer_conserves (sender receiver amount : Nat) (affordable : amount ≤ sender) :
    (sender - amount) + (receiver + amount) = sender + receiver := by
  omega

/-- Approval moves only the difference between the old and new reserves.
Affordability against free funds suffices even before restoring the old reserve. -/
theorem approve_conserves (free previous reserved : Nat) (affordable : reserved ≤ free) :
    (free + previous - reserved) + reserved = free + previous := by
  omega

/-- An allowance withdrawal credits the allowance receiver from the one
logical reserve. The two encrypted views represent that same reserve. -/
theorem withdraw_conserves (reserve receiver amount : Nat) (affordable : amount ≤ reserve) :
    (reserve - amount) + (receiver + amount) = reserve + receiver := by
  omega

end Perc20
