# Combined TriCipher benchmark on AMD Ryzen 9 7950X3D

Benchmark time: 2026-08-17T12:57:01-07:00

## Relation measured

One UltraHonk proof establishes cross-key same-plaintext encryption for a
private `u64` amount, opens an encrypted `u64` bound under key 1, checks
`amount <= bound`, proves ownership of key 1, and binds six public operation
context values. The public statement contains 22 field elements: six context
values, two public keys, two amount ciphertexts, and one bound ciphertext.

The operation tag accepts `transfer`, `approve`, or `transferFrom`. This is a
shared circuit-level measurement, not a full token-operation measurement: it
does not include contract storage, encrypted state transitions, anti-lock
bookkeeping, or nonce consumption.

## Environment

- CPU: AMD Ryzen 9 7950X3D 16-Core Processor, 32 logical CPUs
- CPU frequency range: 545--5,759 MHz
- CPU governor observed after the run: `powersave`
- Memory: 134,113,853,440 B (approximately 128 GB marketed capacity)
- OS: Ubuntu 24.04.4 LTS, kernel 6.8.0-137-generic, x86_64
- Load average observed after the run: 1.39, 0.43, 0.27
- Noir/Nargo: 1.0.0-beta.22 (`c57152f91260ecdb9faad4efc20abb14b6d2ece7`)
- Barretenberg: 5.0.0-nightly.20260522, UltraHonk EVM target
- Foundry: 1.7.1 (`4072e48705af9d93e3c0f6e29e93b5e9a40caed8`)
- Solidity: 0.8.27, optimizer enabled with 200 runs
- EVM: Cancun, local Anvil chain

The CPU governor and shared-host state were recorded but not changed. The
measurement should therefore not be presented as a controlled dedicated-host
benchmark.

## Integrity and tests

- Circuit source SHA-256:
  `252adc7afe2e2ab3597b187256cb413d9825237259a92f6dddaf8b9357213b86`
- Compiled ACIR SHA-256:
  `da917b0bb6dffa9eb77b5ddfcea79c826aac4792ef93ed4e0bcabd31f38d3f5a`
- Noir tests: 15 passed, 0 failed
- Solidity integration tests: 4 passed, 0 failed
- Tampered proof, operation context, and ciphertext public input were rejected

Barretenberg reports 448 ACIR opcodes and 14,340 circuit gates. The UltraHonk
verifier uses a padded domain size of 16,384.

## Timing measurements

Thirty sequential wall-clock measurements were taken. Each starts a fresh CLI
process and includes startup and artifact I/O. Witness timing is `nargo execute
--force`. The verification key was generated before the proving loop. Proof
timing uses `bb prove` with that precomputed key; native verification uses
`bb verify`.

| Metric | Mean | Median | Sample SD |
|---|---:|---:|---:|
| Witness generation | 166.665 ms | 167.208 ms | 5.715 ms |
| Proof generation | 169.322 ms | 167.232 ms | 13.117 ms |
| Native verification | 8.776 ms | 8.653 ms | 0.491 ms |

## Artifact and EVM measurements

| Item | Value |
|---|---:|
| User-facing public inputs | 22 fields / 704 B |
| Raw UltraHonk proof | 8,000 B |
| Verification key | 1,888 B |
| ABI calldata | 8,836 B |
| Solidity verifier runtime bytecode | 16,147 B |
| Full verification transaction | 819,395 gas |
| Base transaction + calldata intrinsic gas | 153,964 gas |
| Verifier execution gas | 665,431 gas |

This proof instance's ABI calldata contained 701 zero bytes and 8,135 non-zero
bytes. UltraHonk proofs are randomized, so calldata intrinsic gas can vary
slightly between generated proofs; verifier execution gas is the stable
component to compare.

## Reproduce

Run this command from the repository root.

```bash
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_tricipher.sh
```

The raw samples and gate report are stored beside this file.
