namespace Perc20

/-- Keep at most `capacity` snapshots from a history ordered newest first. -/
def snapshotWindow (capacity : Nat) (history : List α) : List α :=
  history.take capacity

/-- The history model retains at most the configured number of snapshots. -/
theorem snapshotWindow_length_le (capacity : Nat) (history : List α) :
    (snapshotWindow capacity history).length ≤ capacity := by
  rw [snapshotWindow, List.length_take]
  exact Nat.min_le_left _ _

/-- The account state relevant to accepting an outgoing transfer. -/
structure AccountState where
  capacity : Nat
  balance : Nat
  nonce : Nat
  latestSnapshotId : Nat
  /-- Balances ordered by descending, consecutive snapshot IDs. -/
  history : List Nat

/-- The transfer statement at the account layer, after abstracting away the
cryptographic proof and its other public inputs. -/
structure TransferStatement where
  nonce : Nat
  snapshotId : Nat
  snapshotBalance : Nat
  amount : Nat

namespace AccountState

def initial (capacity balance : Nat) : AccountState :=
  { capacity := capacity
    balance := balance
    nonce := 0
    latestSnapshotId := 0
    history := snapshotWindow capacity [balance] }

/-- An incoming transfer inserts exactly one snapshot, even for a zero credit. -/
def credit (state : AccountState) (amount : Nat) : AccountState :=
  let balance := state.balance + amount
  { state with
    balance := balance
    latestSnapshotId := state.latestSnapshotId + 1
    history := snapshotWindow state.capacity (balance :: state.history) }

/-- Apply credits in list order, with the oldest credit first. -/
def creditMany (state : AccountState) : List Nat → AccountState
  | [] => state
  | amount :: rest => (state.credit amount).creditMany rest

/-- Look up a snapshot by ID, rejecting both future and evicted IDs. -/
def snapshotBalance (state : AccountState) (snapshotId : Nat) : Option Nat :=
  if snapshotId ≤ state.latestSnapshotId then
    state.history[state.latestSnapshotId - snapshotId]?
  else
    none

/-- The abstract debit checks the amount against both the referenced balance
and the current balance. -/
def accepts (state : AccountState) (statement : TransferStatement) : Prop :=
  statement.nonce = state.nonce ∧
  state.snapshotBalance statement.snapshotId = some statement.snapshotBalance ∧
  statement.amount ≤ statement.snapshotBalance ∧
  statement.amount ≤ state.balance

instance (state : AccountState) (statement : TransferStatement) :
    Decidable (state.accepts statement) := by
  unfold accepts
  infer_instance

/-- Debit the sender, advance its nonce, and reset its history on success. -/
def transfer (state : AccountState) (statement : TransferStatement) : Option AccountState :=
  if state.accepts statement then
    let balance := state.balance - statement.amount
    some { state with
      balance := balance
      nonce := state.nonce + 1
      latestSnapshotId := state.latestSnapshotId + 1
      history := snapshotWindow state.capacity [balance] }
  else
    none

end AccountState
end Perc20
