# PERC-20 operation adapter

`PERC20OperationAdapter.sol` connects the combined TriCipher proof to
executable encrypted state transitions. It implements the two-party semantics
described by the current paper; it is not advertised as a drop-in ERC-20.

## Public-input mapping

| Indices | Meaning |
|---:|---|
| 0 | Chain ID |
| 1 | Verifying operation-contract address |
| 2 | Operation tag: transfer = 1, approve = 2, transferFrom = 3 |
| 3 | Transaction caller (`msg.sender`) |
| 4 | Operation counterparty |
| 5 | Current per-caller nonce |
| 6--7 | Key 1 |
| 8--9 | Key 2 |
| 10--13 | Amount ciphertext under key 1 |
| 14--17 | Same amount ciphertext under key 2 |
| 18--21 | Encrypted bound under key 1 |

The adapter checks all context, nonce, key, and current-state fields before
calling the generated UltraHonk verifier. A successful state transition then
increments the caller nonce in the same transaction.

## Operation roles and transitions

| Operation | Caller / key 1 | Counterparty / key 2 | Bound | State transition |
|---|---|---|---|---|
| `transfer(receiver)` | sender | receiver | Active sender balance history | Subtract sender view; add receiver view |
| `approve(receiver)` | owner | allowance receiver | Active owner balance history | Restore previous owner allowance view; debit and store new dual views |
| `transferFrom(owner)` | allowance receiver | owner | Exact current receiver allowance view | Subtract both allowance views; credit caller balance |

`transferFrom` deliberately credits `msg.sender`. Supporting the standard
ERC-20 third-party `to` parameter would require an additional receiver key and
ciphertext relation that the current two-key TriCipher circuit does not prove.

Balances use additive exponential-ElGamal ciphertext arithmetic on Grumpkin.
The Solidity library checks the curve equation `y^2 = x^3 - 17` over Noir's
native BN254 scalar field and uses `(0, 0)` as the identity encoding.

## Anti-lock and replay behavior

Each account has a versioned active balance-history set. Incoming value adds a
post-balance to the current version. Spending or approving increments the
version and inserts only the new post-balance, so all older entries become
inactive without iterating over a Solidity mapping. `transferFrom` requires
the exact current allowance rather than a historical allowance.

Versioning bounds lookup and logical clearing cost, but old storage slots and
active incoming-balance entries still accumulate. A capacity/pruning policy is
required before claiming resistance to storage griefing.

## Reproduce

```bash
./scripts/generate_operation_fixtures.sh
./scripts/test_operations.sh
./scripts/benchmark_operations.sh
```

Tests use real UltraHonk proofs for all three success paths and reject replay,
stale bounds, tampered proofs, and cross-operation/sender/deployment reuse.

## Remaining scope

The adapter does not implement supply creation proofs, token metadata, a DLP
proof during registration, storage pruning/caps, or a standard third-party
`transferFrom(..., to, ...)` role. Registration starts from encrypted zero;
the first successful outgoing TriCipher proof establishes secret-key
possession. The constructor supports atomic genesis initialization, while the
separate bootstrap entry point exists for the fixed-address test harness.
