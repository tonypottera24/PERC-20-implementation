# Can an empty account pay after a credit?

Table S3 of the supplement reports measurements from trials.csv. The
separate same-block schedules in the fixed-group experiment precompute
both proofs. Here a second payer starts its prover only after the first
payment has settled. The two transactions occupy consecutive local blocks.

## Reproduce

With the repository's pinned Noir, Barretenberg and Foundry tools and
Python 3.14, run from the implementation root.

    python3 -m venv .tools/receipt
    .tools/receipt/bin/python -m pip install -r scripts/requirements-receipt.txt
    export PYTHONDONTWRITEBYTECODE=1
    .tools/receipt/bin/python scripts/test_receipt.py
    .tools/receipt/bin/python scripts/benchmark_receipt.py solidity/out/receipt.csv
    (cd lean && lake build)

For a quick check add --sizes 4 --trials 1 to the benchmark command.
The output uses fresh keys, randomness and proofs. Expect different roots,
transaction IDs, gas and timings. No live network, funded accounts or
external registration are involved.

## Input boundary and checks

For each width m we initialize n = 2m accounts on a local Cancun chain.
A, B and C occupy indices 1, 2 and 3. B and C have zero, the other
accounts each have 100. The initializer generates random Grumpkin keys,
viewing keys and encrypted genesis rows. A and B use the same ordered
indices 1 through m and separate local outboxes. The contract uses
preallocated counters and the original positive-payment verifier.
We restore genesis after one warm-up and after each of five measured
trials per width. Keys and the first tag recur across these independent
resets. Within a trial each transaction uses fresh, full-width coins.

1. A proves a payment of 30 to B and constructs a notification vector.
   The public relay submits only the original settle calldata.
2. On a successful receipt, the harness launches forward_receipt.py
   with a fresh process and working directory. The public circuit and
   verification key are preinstalled. Inputs are the local node port,
   transaction ID, public key directory, genesis root, B's own index and
   two secrets, the complete encrypted vector, plus an instruction
   to send 20 to C on the stated list. B starts with (0,0). No incoming
   amount, A witness, prior encryption coins or successor rows are
   passed. This is process separation for a functional test, not a
   sandbox against a malicious host. Diagnostic outputs are private
   to the harness.
3. B reads the canonical successful call, verifies its settlement event,
   preceding root, stored checkpoint and live root. It reads all n
   ciphertext rows at that block and rebuilds the root using the
   registered keys. This local scanner assumes a trusted node with one
   transaction per block and treats mining as final. It never makes a
   recipient-specific row request.
4. B decrypts its notice and checks both change ciphertexts and both
   post-state ciphertexts using the same Noir opening functions as the
   payment circuit. It computes the integer addition locally. Only after
   these checks does it write the witness and run Nargo and Barretenberg.
   The harness matches the new reference to the settled tag and submits
   the second packet through the same relay.
5. After both calls the harness separately replays both historical
   checkpoints, checking A, B and C including C's cover update and A's
   later zero credit. A payer uses its exact local outgoing call and
   amount. The final balance and outgoing-counter pairs must equal
   (70,1), (10,1) and (20,0). Each warm-up also checks refusal of missing
   and damaged notices, an independently sealed 29 for the genuine
   credit of 30, wrong prior balance or counter, and repeated settlement.

## Wire format and limits

Each selected index gets an 88-byte [PyNaCl sealed box](https://pynacl.readthedocs.io/en/latest/public/#nacl-public-sealedbox).
The cleartext is a 32-byte digest followed by an unsigned, big-endian
8-byte credit, zero for the payer and covers. The digest is SHA-256 of
the ASCII string PERC20-RECEIPT-v1, the 32-byte big-endian account
index and SHA-256 of the canonical binary settlement calldata including
its selector. That call includes both domain words, the tag, selected
indices and proof. The vector concatenates boxes in public index order.
No recipient header or change to the contract is needed.

This prototype passes each complete vector through local memory. A
deployment needs authenticated independent viewing keys, hidden network
origins, reliable dissemination, durable private wallet state and
authenticated finality. A missing or invalid notice can stall the
selected nonpayer, even for a cover update. The ledger does not enforce
notice availability. The update returns a new immutable cursor only on
success. Persist it atomically with the event position before processing
the next event. Archive outgoing calls and their notices for exact retry.
The experiment creates one outbox per one-shot payer. It does not
implement a persistent notification service or a reorganization policy.
See [the conditional extension](../../docs/relay-simulation.md#visible-notices).

## Timing and cost

The first and second local times measure submission through receipt on
Anvil. They are separate from the recipient's ready time, measured from
receipt availability through the return of B's complete packet. Ready
includes process startup, compiling the local check, the public scan,
opening checks, witness generation, proof generation, path construction,
notification encryption, outbox commit and process I/O. It excludes
initial circuit and verifier setup, network propagation, a real consensus
wait and the second submission. Scan includes event checks and all row
reads. Update includes decryption and local Noir execution. Witness and
prove are separate Nargo and Barretenberg intervals. Seal measures B's
complete outgoing vector. These intervals have independent medians.
Gas and calldata include only the actual on-chain transactions.

| m | Scan ms | Update ms | Witness ms | Prove ms | Seal ms | Ready ms | Notice bytes | First gas | Second gas |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 4 | 35.381 | 81.190 | 85.825 | 198.344 | 2.073 | 589.364 | 352 | 1,260,513 | 1,304,537 |
| 8 | 36.752 | 81.709 | 89.213 | 270.095 | 4.029 | 672.484 | 704 | 1,660,984 | 1,749,290 |
| 16 | 40.948 | 83.064 | 97.987 | 404.012 | 7.941 | 830.136 | 1,408 | 2,428,644 | 2,605,991 |
| 32 | 48.173 | 83.722 | 113.843 | 623.927 | 15.895 | 1,078.159 | 2,816 | 3,911,188 | 4,269,224 |
| 64 | 61.316 | 83.738 | 147.373 | 1,060.932 | 32.047 | 1,576.909 | 5,632 | 6,916,255 | 7,646,404 |
| 128 | 80.082 | 83.901 | 214.225 | 1,896.012 | 63.882 | 2,527.698 | 11,264 | 13,001,111 | 14,520,233 |
