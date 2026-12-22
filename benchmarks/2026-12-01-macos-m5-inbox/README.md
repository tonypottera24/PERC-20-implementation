# Bounded history and holder-merged inbox

Apple M5, Cancun EVM, Anvil chain ID 31337, and the pinned dependencies
in the implementation root. Run the matched comparison with:

    PYTHONDONTWRITEBYTECODE=1 python3 scripts/benchmark_inbox.py solidity/out/inbox-benchmark

The script verifies 66 generated UltraHonk proofs and launches independent
loopback Anvil deployments. Both policies use the same transfer circuit,
Grumpkin arithmetic, verifier, and ordered credits. The inbox adapter
implements just holder-merged, split-balance payments in the EVM setting.

The first transfer supplies eight spendable units as an equal starting
condition. Additional one-unit credits range from zero through sixteen.
The one-unit spend branch starts with a proof prepared before the credits.
The nine-unit spend branch needs at least one such credit. The branches
are independent checkpointed executions from each measured prefix.

- prefix_receipts.csv records 17 measured prefixes per policy. Receipt sums
  exclude setup and include every intervening credit and the completed
  spend. The fresh branch also includes the merge when required. The
  funded branch records the additional mined revert separately.
- scheduled_workloads.csv joins those observations with six prescribed
  execution delays under each of three synthetic arrival schedules.
  Equal incoming counts deliberately reuse the same prefix observation.
  These are deterministic scenarios and do not estimate network delays.
- fresh_activation_transactions counts committed transactions required
  after credit and before a funded spend can succeed. An inbox merge and
  the spend may be ordered in the same block. The count makes no claim
  about the time between those transactions.
- The held inbox proof assumes the holder waits to merge. Each measured
  merge is also checked to invalidate the previously held version.

Independent proof generations change some calldata bytes, so absolute
receipt totals can differ slightly across runs. Snapshot availability and
expiry outcomes are deterministic for these state transitions.
