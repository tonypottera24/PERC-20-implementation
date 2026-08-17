# Encrypted less-or-equal benchmark on AMD Ryzen 9 7950X3D

Benchmark time: 2026-08-17T19:30:55Z

## Environment

- CPU: AMD Ryzen 9 7950X3D 16-Core Processor, 32 logical CPUs
- CPU frequency range: 545--5,759 MHz
- CPU governor observed after the run: `powersave`
- Memory: 134,113,853,440 B (approximately 128 GB marketed capacity)
- OS: Ubuntu 24.04, kernel 6.8.0-137-generic, x86_64
- Temporary storage: NVMe-backed ext4 root filesystem
- Load average observed after the run: 0.83, 0.57, 0.32
- Noir/Nargo: 1.0.0-beta.22 (`c57152f91260ecdb9faad4efc20abb14b6d2ece7`)
- Barretenberg: 5.0.0-nightly.20260522, UltraHonk EVM target
- Foundry: 1.7.1 (`4072e48705af9d93e3c0f6e29e93b5e9a40caed8`)
- Solidity: 0.8.27, optimizer enabled with 200 runs
- EVM: Cancun, local Anvil chain

The CPU governor and host load were recorded and left unchanged.
The machine was shared during this benchmark.

## Integrity and test results

- Circuit source SHA-256:
  `f2a674070168e544c6e7528975402b4de07d80576b58be528bdc8c3d2c2f3288`
- Compiled ACIR SHA-256:
  `84e48a071bf57e5872c46fa9fb5b3ecd9b5fbdbe7a9e71134623d2ee7b0a7c2f`
- Noir tests: 10 passed, 0 failed
- Solidity integration tests: 3 passed, 0 failed
- Tampered proof and tampered public input were both rejected

Barretenberg reports 136 ACIR opcodes and 6,489 circuit gates. The UltraHonk
verifier uses a padded domain size of 8,192.

## Timing measurements

Thirty sequential wall-clock measurements were taken. Each measurement starts
a fresh CLI process and includes process startup and artifact I/O. Witness
timing is `nargo execute --force`. The proving and verification keys were
generated before the proving loop. Proof timing is `bb prove` with the
precomputed verification key; native verification is measured separately with
`bb verify`.

| Metric | Mean | Median | Sample SD |
|---|---:|---:|---:|
| Witness generation | 155.376 ms | 153.329 ms | 5.263 ms |
| Proof generation | 104.419 ms | 100.610 ms | 8.724 ms |
| Native verification | 9.098 ms | 8.984 ms | 0.368 ms |

## Artifact and EVM measurements

| Item | Value |
|---|---:|
| User-facing public inputs | 10 fields / 320 B |
| Raw UltraHonk proof | 7,616 B |
| Verification key | 1,888 B |
| ABI calldata | 8,068 B |
| Solidity verifier runtime bytecode | 15,616 B |
| Full verification transaction | 787,030 gas |
| Base transaction + calldata intrinsic gas | 142,132 gas |
| Verifier execution gas | 644,898 gas |

The measured calldata contained 663 zero bytes and 7,405 non-zero bytes. The
proof is randomized, so intrinsic calldata gas varies slightly across generated
proofs. Verifier execution gas matched the macOS run exactly.

## Reproduce

Run this command from the repository root.

```bash
PERC20_BENCHMARK_RUNS=30 ./scripts/benchmark_encrypted_leq.sh
```

The raw samples are stored beside this file.
