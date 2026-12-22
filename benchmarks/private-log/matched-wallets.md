# Matched payment costs

[Table 12 data](matched-wallets.csv) records all 90 measured EVM receipts
and wallet times. The offline checks require only Python 3.11 or newer.
Run these commands from the implementation root.

    python3 scripts/test_matched_wallets.py
    python3 scripts/report_matched_wallets.py

To repeat the full experiment, install the pinned [toolchain](../../TOOLCHAIN.md)
and the Python dependencies used by the [incremental wallet](incremental.md).
Use a separate output file. Run the benchmarks sequentially because the
verifier generators share temporary output locations.

    .tools/receipt/bin/python scripts/benchmark_matched_wallets.py solidity/out/matched-wallets.csv
    python3 scripts/report_matched_wallets.py solidity/out/matched-wallets.csv

## Observations

The table gives medians of three ten-payment totals. Payer and recipient
times include their own reads and updates. The payer also prepares the
packet. Gas counts all ten receipts. See the reporter for trial values.

| Design | Payer (s) | Recipient (s) | Combined (s) | Gas | Call bytes | Off-chain notice bytes |
|---|---:|---:|---:|---:|---:|---:|
| List of 4 | 4.32 | 1.29 | 5.61 | 13,330,884 | 113,960 | 3,520 |
| List of 128 | 24.85 | 1.31 | 26.16 | 142,900,120 | 881,640 | 112,640 |
| Log, stride 4 | 36.99 | 2.01 | 38.99 | 10,092,747 | 104,040 | 0 |

For payments 1 through 5 the log took 6.96 seconds and the list of 128
took 12.94 seconds. For payments 6 through 10 the log took 32.28 seconds
and the list of 128 took 13.21 seconds. The second half includes five
recursive payments and the first checkpoint for each wallet.

## Workload

All arms start from 256 enrolled accounts. Account zero holds one unit
and all others start empty. Wallets zero and one pass the unit back and
forth ten times. Each payer uses the latest settled state. A local
relayer submits one call per block, with mining treated as final. Every
call goes through a deployed verifier. There are no synthetic records in
these traces. Each wallet reads the settlement independently. The
harness checks both balances and outgoing versions after every call.
Final balances are (1, 0) and both versions are five.

The two list arms use the same registry, preallocated counters and the
first 4 or 128 accounts as a fixed list. These contiguous indices share
Merkle paths. The log runs on a separate node with the same chain ID,
contract address, account count, balances and Cancun rules. Its keys are
independent. It checks a direct proof at heights 0 through 4 and a
recursive proof at heights 5 through 9. After payment nine each wallet
certifies its first four records. Payment ten uses this saved prefix.
Both adapters use a transaction gas limit of 2^24.

Run each arm once to warm it up. Then rotate the order across three
trials so each arm runs first, second and last once. Restore genesis
and reset the wallet cursors between arms. Fresh proof randomness
changes transaction hashes and gas. The first, middle and last trials
remain in the CSV in execution order. The reporter checks trial
positions, transfer sequence, blocks, versions, sizes and timing sums.

## Measurement boundaries

* Prepare runs from an up-to-date payer to a complete packet in memory.
  It includes path construction, witness generation, proving, local
  verification performed by the recursive client, encoding and any
  encrypted notices. Witness and prove are components of prepare.
* Read sums two independent local RPC reads and checks of the finalized
  transaction, block and event. Each list client also reads all 256
  live rows serially at that block and validates the root. The log
  client checks the event against the contract height and digest.
* Sync sums the two local updates. The list checks encrypted deltas and
  openings, with the notice vector supplied locally. The log processes
  the new record, including any checkpoint generation and verification.
* Total is prepare plus both reads and both updates. It measures summed
  work on the two active wallets. The reporter also splits this work
  by role. The payer prepares, reads and updates. The recipient reads
  and updates. Roles alternate between wallets. Setup, compilation of the circuit
  families, durable wallet storage, relay and notice transport, EVM
  execution time and mining delay are outside these timers. Prover
  process startup and file I/O are inside. This experiment permits one
  payment at a time with no competing draft or retry. The list harness
  times the internal draft and notification steps before persistence.
  Normal list issuance still pins calls in the durable outbox.
* Gas is the receipt charge including calldata. It excludes enrollment
  and deployment. Call bytes count the full input. Notice bytes count
  only the separate off-chain vector. Log notices are inside the call.
* For each metric, sum the ten measurements within a trial first, then
  report the median of the three sums. First-five and last-five figures
  use the same procedure over their respective halves. Medians of
  components need not sum to the median total. The report includes all
  trial totals alongside the medians.

Only the two active wallets are timed. Other list members and log
observers may incur additional work. The lists expose different
candidate sets and use a full registry reader. The log uses a different
proof relation and event reader. These are implementation costs for one
sequential workload. They do not quantify anonymity, isolate the cost of
a particular primitive or measure concurrent throughput.
