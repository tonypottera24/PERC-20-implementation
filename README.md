# PERC-20 reference implementation

The evaluation uses the included Noir circuits and Barretenberg UltraHonk.
These runs do not verify earlier estimates for a Groth16 implementation.

## Current scope

The artifact contains two circuits for exponential ElGamal ciphertexts on
Noir's native embedded curve. `encrypted_leq` is the smaller reconstruction
baseline. `tricipher` is the combined relation and proves in one
UltraHonk proof that:

1. two ciphertexts under different public keys encrypt the same private
   64-bit amount, using independent canonical non-zero randomness;
2. the prover knows the canonical non-zero secret key for the first public
   key;
3. a public bound ciphertext under that key decrypts to a private 64-bit
   bound, and `amount <= bound`; and
4. the proof's public statement contains a domain-separated operation context:
   chain ID, contract address, operation type, sender, counterparty, and nonce.

The accepted operation tags are `transfer`, `approve`, and `transferFrom`.
They reuse the same cryptographic relation; the caller is responsible for
mapping each operation's account roles and current encrypted state to the
public inputs.

The smaller `encrypted_leq` circuit proves that:

1. the prover knows the secret key corresponding to the public ElGamal key;
2. the public amount ciphertext decrypts to a private 64-bit `amount`;
3. the public bound ciphertext decrypts to a private 64-bit `balance`; and
4. `amount <= balance`.

Using `u64` witnesses makes the integer domain explicit and prevents field
wraparound from being interpreted as a valid comparison. Neither circuit
reveals its plaintexts or secret key. Scalar witnesses are range-checked
against the Grumpkin scalar modulus rather than silently reduced modulo it.

Noir's native embedded curve differs from Ethereum BN254 G1. Measurements
of this UltraHonk implementation cannot establish proof sizes or gas costs
for Groth16 or the BN254 precompiles.

## Layout

- `noir/encrypted_leq`: circuit, tests, and a valid proving fixture.
- `noir/tricipher`: combined cross-key equality, encrypted bound, comparison,
  and operation-context circuit.
- `solidity/src/PERC20OperationAdapter.sol`: context/nonce enforcement,
  encrypted balance and allowance transitions, and versioned anti-lock state.
- `solidity/fixtures`: valid transfer, approve, and transferFrom proofs.
- `solidity/test`: valid-proof and tamper-rejection tests for the generated verifier.
- `benchmarks`: checked-in raw samples and measurement notes.
- `scripts/bootstrap_noir.sh`: installs pinned tools under `.tools`.
- `scripts/bootstrap_foundry.sh`: installs and checksum-verifies pinned Foundry tools.
- `scripts/test_encrypted_leq.sh`: formats, compiles, and tests the circuit.
- `scripts/prove_encrypted_leq.sh`: generates and verifies an UltraHonk proof and Solidity verifier.
- `scripts/test_solidity_verifier.sh`: runs the Solidity integration tests.
- `scripts/benchmark_encrypted_leq.sh`: records timing, size, bytecode, and local-EVM gas data.
- `scripts/test_tricipher.sh`: formats, compiles, and tests the combined circuit.
- `scripts/prove_tricipher.sh`: generates and verifies the combined UltraHonk proof and verifier.
- `scripts/test_tricipher_verifier.sh`: runs combined-proof Solidity integration tests.
- `scripts/benchmark_tricipher.sh`: measures the combined proof locally or on the benchmark host.
- `scripts/generate_operation_fixtures.sh`: generates all three operation proof fixtures.
- `scripts/test_operations.sh`: runs the 11 real-proof/state/rejection operation tests.
- `scripts/benchmark_operations.sh`: sends real operation transactions to local Anvil and records gas.

## Quick start

```bash
./scripts/bootstrap_noir.sh
./scripts/bootstrap_foundry.sh
./scripts/test_encrypted_leq.sh
./scripts/test_solidity_verifier.sh
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_encrypted_leq.sh
./scripts/test_tricipher.sh
./scripts/test_tricipher_verifier.sh
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_tricipher.sh
./scripts/generate_operation_fixtures.sh
./scripts/test_operations.sh
./scripts/benchmark_operations.sh
```

The pinned versions are documented in `TOOLCHAIN.md`.

## Scope boundary

The operation adapter now compares every context field, atomically consumes a
per-caller nonce, performs encrypted balance/allowance transitions, and keeps
a versioned active balance-history set. It follows the paper's two-party
`transferFrom` semantics, where the allowance receiver is also the recipient.

This remains a reference operation layer rather than a complete token:
deployment/supply proofs, registration DLP proofs, third-party `to` support,
and a capacity/pruning policy for historical storage remain outside this implementation.
See `solidity/README.md` for the exact boundary.
