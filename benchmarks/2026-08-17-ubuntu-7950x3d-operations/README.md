# PERC-20 operation benchmark on AMD Ryzen 9 7950X3D

Benchmark time: 2026-08-17T13:23:11-07:00

## Scope measured

The measurement sends real Cancun transactions to the operation adapter using
one valid 8,000-byte combined UltraHonk proof per operation. Gas includes ABI
calldata, verifier execution, Grumpkin ciphertext addition/subtraction,
balance/allowance storage, versioned anti-lock membership, nonce consumption,
and the operation event.

It does not include verifier/adapter deployment, supply initialization proofs,
user-registration proofs, off-chain proof generation, or a storage
capacity/pruning policy. `transferFrom` follows the paper's two-party behavior:
the allowance receiver calls and receives the value itself.

## Environment and method

- CPU: AMD Ryzen 9 7950X3D, 32 logical CPUs
- OS: Ubuntu 24.04.4 LTS, kernel 6.8.0-137-generic, x86_64
- Post-run load average: 0.00, 0.06, 0.16
- Foundry: 1.7.1; Solidity: 0.8.27 with optimizer 200 runs
- EVM: Cancun, Anvil chain ID 31337
- Combined verifier execution baseline: 665,431 gas
- Adapter runtime bytecode: 8,651 B
- Adapter source SHA-256:
  `31aedfb3bc571107c273e791323be00bb8f76e236990d2fd7344e5c74d6d9bf2`
- Operation-test source SHA-256:
  `4134697bfe9803269d0ad55b3ff115c74d1b719aaca092865d3a39de212dbead`

The harness deploys the generated verifier, installs adapter runtime bytecode
at the fixture's context-bound address `0x1234`, initializes an encrypted
100-token balance, registers the receiver, and sends transactions from Anvil-
impersonated fixture addresses. Transfer is measured from the initial snapshot;
approve and transferFrom are measured sequentially because transferFrom consumes
the stored approval.

EVM gas is deterministic for the same state, calldata, bytecode, and hardfork;
the AMD run confirms artifact reproducibility rather than CPU-dependent speed.

## Results

| Operation | Calldata | Intrinsic gas | Execution gas | Full transaction gas |
|---|---:|---:|---:|---:|
| transfer | 8,868 B | 154,320 | 892,397 | 1,046,717 |
| approve | 8,868 B | 154,296 | 956,649 | 1,110,945 |
| transferFrom | 8,868 B | 154,236 | 841,521 | 995,757 |

The shared verifier accounts for approximately 74.6%, 69.6%, and 79.1% of
the respective execution-gas totals. Intrinsic gas differs slightly because
the three randomized proof fixtures contain different counts of zero bytes.

## Validation

All 11 operation integration tests passed on both macOS and the Ubuntu host.
The success paths use real proofs for transfer, approve, and the combined
approve-to-transferFrom flow. Negative tests cover proof replay, stale balance
history, stale allowance, tampered proof, and cross-operation, cross-sender,
and cross-deployment use.

Reproduce with:

```bash
./scripts/benchmark_operations.sh
```

Raw gas/calldata counts are stored in `operation_gas.csv` beside this file.
