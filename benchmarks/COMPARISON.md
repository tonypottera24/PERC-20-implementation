# Benchmark comparison and comparability limits

The combined Route 1 circuit is now connected to an executable operation
adapter. It implements cross-key same-plaintext encryption, an encrypted `u64`
bound and less-or-equal check, key ownership, operation context, encrypted
balance/allowance updates, versioned anti-lock membership, and nonce
consumption. It is not yet a complete token deployment or bounded-storage
design.

The earlier estimates and the measured implementation do not use the same proof system or documented
methodology. The comparison below is therefore an audit of existing claims,
not evidence that one implementation is faster overall.

| Metric | Earlier estimates | Combined circuit on AMD Ryzen 9 7950X3D | Comparability |
|---|---:|---:|---|
| Backend | Claimed Groth16 / R1CS | Barretenberg UltraHonk / ACIR | Different proof systems |
| Implemented relation | Equality, DLP, and Chaum--Pedersen claims | Cross-key equality + encrypted LEQ + context | Relations are not demonstrably identical |
| Circuit size | 892--2,341 R1CS constraints | 14,340 UltraHonk gates | Units are not interchangeable |
| Raw proof | 256--768 B | 8,000 B | 10.42--31.25x larger only if the old values are also raw proofs |
| Witness generation | 8--15 ms | 166.665 ms mean | 11.11--20.83x slower, but old methodology was not recorded |
| Proof generation | 180--420 ms | 169.322 ms mean | 5.9--59.7% lower, but relation/backend methodology differ |
| Native verification | Not reported | 8.776 ms mean | New measurement |
| Public inputs | Not reported | 22 fields / 704 B | New measurement |
| ABI calldata | Operation `Size` of 756--1,325 B, undefined | 8,836 B for one combined proof | Old and new definitions differ |
| Verification gas | Not isolated | 665,431 execution gas | New verifier-only component measurement |
| Full operation gas | 3.89--6.47M | 0.996--1.111M | New adapter scope is narrower than a complete deployment |

The earlier comparison with Zether reports a 1.3 KB PERC-20 proof. If
that means a 1,300-byte raw proof, Route 1's 8,000-byte proof is 6.15x larger.
This calculation is provisional because the paper does not define whether
1.3 KB means raw proof, ABI encoding, calldata, or multiple proofs.

## Standalone LEQ versus combined TriCipher

Both rows below were measured on the AMD Ryzen 9 7950X3D with the same pinned toolchain,
30 sequential runs, and the same shared-host caveat. This is the valid
apples-to-apples comparison within the reconstructed artifact.

| Metric | Standalone encrypted LEQ | Combined TriCipher | Change |
|---|---:|---:|---:|
| ACIR opcodes | 136 | 448 | +229.4% |
| UltraHonk gates | 6,489 | 14,340 | +121.0% |
| Witness mean | 155.376 ms | 166.665 ms | +7.3% |
| Prove mean | 104.419 ms | 169.322 ms | +62.2% |
| Native verify mean | 9.098 ms | 8.776 ms | -3.5% |
| Raw proof | 7,616 B | 8,000 B | +5.0% |
| Public inputs | 320 B | 704 B | +120.0% |
| ABI calldata | 8,068 B | 8,836 B | +9.5% |
| Verifier runtime bytecode | 15,616 B | 16,147 B | +3.4% |
| Verifier execution gas | 644,898 | 665,431 | +3.2% |

Native verification's 3.5% decrease should be treated as timing noise, not an
optimization result. UltraHonk proof and verifier sizes depend mainly on the
padded circuit domain: the combined circuit moves from 8,192 to 16,384, yet
its verifier execution gas grows only 3.2% in this backend/version.

## Earlier estimates and measured operation gas

The new rows include transaction intrinsic gas, one combined proof, verifier,
encrypted state arithmetic, storage/history updates, nonce consumption, and
events. The percentages are arithmetic differences, not controlled speedup
claims: the old contracts and raw methodology are unavailable, and the new
adapter does not implement deployment/user-init proofs or storage pruning.

| Operation | Earlier estimates | Reconstructed Route 1 | Arithmetic difference |
|---|---:|---:|---:|
| transfer | 6,470,000 | 1,046,717 | 83.8% lower |
| approve | 4,230,000 | 1,110,945 | 73.7% lower |
| transferFrom | 3,890,000 | 995,757 | 74.4% lower |

Each operation has 8,868 B of ABI calldata, versus the paper's undefined
756--1,325 B `Size` values. The new measurement therefore cannot support the
paper's compact-size claim even though its measured gas is lower.

## Standalone LEQ hardware comparison

| Environment | Witness mean | Prove mean | Native verify mean |
|---|---:|---:|---:|
| Apple M5 / macOS 26.6.1 | 96.592 ms | 91.550 ms | 11.377 ms |
| AMD Ryzen 9 7950X3D / Ubuntu 24.04 | 155.376 ms | 104.419 ms | 9.098 ms |

Both AMD runs used a Ryzen 9 7950X3D processor.
Relative to the M5 run, the AMD run was 60.9% slower for witness generation,
14.1% slower for proving, and 20.0% faster for native verification. Median
differences were respectively 61.8% slower, 10.6% slower, and 16.7% faster.
These are platform observations, not general CPU rankings: the benchmark
includes CLI startup and file I/O, the AMD host was shared, and its governor
was `powersave`.

## Interpretation

The earlier Groth16 and R1CS figures, 256--768 B proof sizes and timings
do not describe the UltraHonk implementation measured here. The operation
measurements cover the two-party form of `transferFrom` and have a narrower
scope than the earlier 3.89--6.47M gas estimates. These runs do not support
the earlier 21.1% comparison with Zether because no matched Zether
configuration was measured in this experiment. Full deployment, user
initialization and bounded history storage remain unmeasured here.
