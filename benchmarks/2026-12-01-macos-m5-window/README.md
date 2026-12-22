# Bounded-history replay on Anvil

The measurement host was an Apple M5 running macOS 27.2.1. The Noir,
Barretenberg, Foundry, and Solidity pins are in the repository's toolchain
file. The EVM configuration was Cancun with chain ID 31337. Each capacity
ran on a fresh local chain with identical proofs, genesis, and addresses.

Run from the implementation root.

```bash
bash scripts/benchmark_window.sh
PERC20_PROOF_TIMINGS="$PWD/solidity/out/window-benchmark/proof_refresh.csv" \
  python3 scripts/generate_window_fixtures.py
```

The outputs are under `solidity/out/window-benchmark`. The optional first
argument to the benchmark script overrides the directory. The checked-in
directories are one recorded run.

- `k0` is the unbounded ID-indexed control. The other capacities are 1, 4,
  8, and 16. Capacity 1 is latest-only.
- `operation_gas.csv` records 32 credits and one fresh-proof withdrawal
  from the receiver's own balance via `transfer`. Receipt gas includes
  intrinsic and calldata charges. Proofs may differ byte-for-byte between
  independent regenerations, which can change calldata gas slightly.
- `window_survival.csv` records whether a consistent `eth_call` replay of
  the held proof passes after each number of intervening credits. A failure
  must have the contract's bound-admissibility error. It is an observed
  prefix boundary, not a distribution of real-world workload.
- `history_storage.csv` records 33 queried commitment mapping keys per
  account, read before the final fresh-proof transaction. Count nonzero
  values to obtain occupied cells. Prior history becomes ineligible on reset
  even when a physical cell is still occupied.
- `proof_refresh.csv` contains 30 alternating trials per candidate.
  The Nargo witness and Barretenberg prove-and-verify steps include process
  startup and I/O. They exclude wallet work, network latency, and admission.

Use credits 17 through 32 for the steady segment. The selected execution-gas
medians are 821,352 (unbounded), 785,579 (latest-only), and 787,679
(capacities 4, 8 and 16). At the end of the 32 credits, each account had
33 physical commitments for the unbounded control and exactly the
configured capacity in the bounded deployments.

The `operations` subdirectory reproduces the three-role measurement with
one fixture generation shared across capacities. To repeat that comparison:

```bash
bash scripts/generate_operation_fixtures.sh
for capacity in 0 1 4; do
  PERC20_USE_PREGENERATED_FIXTURES=1 PERC20_HISTORY_CAPACITY="$capacity" \
    PERC20_BENCHMARK_OUTPUT="$PWD/solidity/out/operation-roles/k$capacity" \
    bash scripts/benchmark_operations.sh
done
```
