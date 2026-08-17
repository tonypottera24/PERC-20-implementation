# Encrypted less-or-equal benchmark

Date: 2026-08-17  
This local run measures a single platform.

## Environment

- CPU: Apple M5, 10 logical CPUs
- Memory: 32 GiB
- OS: macOS 26.6.1 (build 25G76), arm64
- Noir/Nargo: 1.0.0-beta.22 (`c57152f91260ecdb9faad4efc20abb14b6d2ece7`)
- Barretenberg: 5.0.0-nightly.20260522, UltraHonk EVM target
- Foundry: 1.7.1 (`4072e48705af9d93e3c0f6e29e93b5e9a40caed8`)
- Solidity: 0.8.27, optimizer enabled with 200 runs
- EVM: Cancun, local Anvil chain

## Relation and circuit size

The ten public field elements encode the ElGamal public key and the two
ciphertexts `(R_amount, S_amount)` and `(R_bound, S_bound)`. The private
witness contains a canonical non-zero Grumpkin scalar and two `u64` values.
The circuit enforces:

1. `0 < secret_key < q` and `public_key = secret_key * G`;
2. `S_amount - secret_key * R_amount = amount * G`;
3. `S_bound - secret_key * R_bound = balance * G`; and
4. `amount <= balance` in the unsigned 64-bit integer domain.

Barretenberg reports 136 ACIR opcodes and a circuit size of 6,489 gates. The
UltraHonk verifier pads this to a domain size of 8,192 (`LOG_N = 13`).

## Measurements

Thirty sequential wall-clock measurements were taken. Every measurement
starts a fresh CLI process and therefore includes process startup and artifact
I/O. Witness timing is `nargo execute --force`. The proving key and
verification key were generated before the proving loop; proof timing is
`bb prove` with that precomputed verification key and does not include native
verification. Native verification is measured separately with `bb verify`.

| Metric | Mean | Median | Sample SD |
|---|---:|---:|---:|
| Witness generation | 96.592 ms | 94.757 ms | 6.059 ms |
| Proof generation | 91.550 ms | 90.950 ms | 3.635 ms |
| Native verification | 11.377 ms | 10.781 ms | 2.446 ms |

The raw samples are stored beside this file. These numbers describe this
Apple M5 machine only. A comparison should either use this
declared environment consistently or rerun all compared systems on the target
Ubuntu/AMD machine.

## Artifact and EVM measurements

| Item | Value |
|---|---:|
| User-facing public inputs | 10 fields / 320 B |
| Raw UltraHonk proof | 7,616 B |
| Verification key | 1,888 B |
| ABI calldata | 8,068 B |
| Solidity verifier runtime bytecode | 15,616 B |
| Full verification transaction | 786,982 gas |
| Base transaction + calldata intrinsic gas | 142,084 gas |
| Verifier execution gas | 644,898 gas |

The calldata contains the four-byte selector plus ABI encoding of one 7,616 B
proof and ten public inputs. Proof bytes are randomized, so the zero-byte
count and therefore intrinsic calldata gas can vary slightly between proofs;
the measured sample had 667 zero bytes and 7,401 non-zero bytes. The verifier
execution gas remained 644,898 in repeated local transactions.

The generated runtime bytecode is below the EIP-170 limit of 24,576 B. The
Foundry integration suite accepts the valid fixture and rejects a tampered
proof and a tampered public input.

## Reproduce

From the repository root:

```bash
./scripts/bootstrap_noir.sh
./scripts/bootstrap_foundry.sh
./scripts/test_encrypted_leq.sh
./scripts/test_solidity_verifier.sh
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_encrypted_leq.sh
```

Generated proofs, verifier source, logs, and a machine-readable summary are
written under `noir/encrypted_leq/target/` and are ignored by
Git.
