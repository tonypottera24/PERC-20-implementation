# Six verifiers in one registry

The experiment checks the public delivery rule in Section 6.4 of the journal
draft using one local Cancun registry of 256 synthetic accounts. See
[the simulation argument](../../docs/relay-simulation.md) for its scope.
The tag and proof assumptions are independent of these execution checks.

## Reproduction

With the pinned [toolchain](../../TOOLCHAIN.md), run from the repository root.

    export PYTHONDONTWRITEBYTECODE=1
    python3 scripts/test_relay.py
    python3 scripts/benchmark_relay.py solidity/out/relay

The first command reads the committed CSV files and requires no prover.
The second regenerates all six sets of overlap fixtures. Append --reuse
if scripts/benchmark_overlap.py has already built all six sizes.
The proofs use public fixture keys and deterministic encryption coins.

Each width uses its own generated Solidity verifier. The six registry
entries have different addresses. The family.csv file lists each generated
VK_HASH and number of user inputs, excluding backend-specific overhead.
These values identify the circuits. They say nothing about independence
of the setup distributions.

The first 2m genesis rows of the 256-account registry agree with each
smaller fixture. For each width m we rebuild the sibling path to the full
genesis root. The selected rows, statement and proof remain unchanged. An
isolated read-only call confirms admissibility of each of the twelve calls.
The recorded transaction gas may vary with proof bytes.

## Reading deliveries.csv

In the synthetic test, first means A paying C 40 and pending means B
paying F 10. Each has six different public lists. We intentionally
exercise a relay with competing packets across lists, outside the optional
wallet filter. The descriptive handle names are fixture annotations.
The predicted bit uses only handle lookup and label equality. Labels are
assigned on first occurrence of each public tag.

Restore genesis for each choice of initial payer and ordered widths a,b.
Issue all packets before scheduling. The four rows are the following calls.

1. Deliver the initial payer's packet at width a.
2. Deliver that payer's packet at width b, a repeat when the widths agree.
3. Deliver the other payer's packet at width b, still referencing genesis.
4. Retry the first packet byte for byte.

Each label is marked only on successful delivery. The predictor receives
no EVM decision or secret as input. Compare predicted with observed
receipt status. The driver also checks exact mined calldata, tag and event
root, the stored checkpoint, and absence of logs and state changes on
rejection. The root column is the live root after that call.

There are 72 schedules, 288 deliveries, 144 settlements and 144 rejections.
Step two accounts for 60 cross-width rejections and 12 identical repeats.
Step four adds 72 repeats. For each of 36 pairs of accepting calls, reversing
their order leaves the same final live root. The intermediate checkpoints
can differ. The test script also renames handles and labels before replay.
These schedules reuse twelve proofs and do not constitute independent
samples of privacy or evidence for cryptographic simulation.

## Payments and cancellation with notices

This separate deployment uses the [receipt environment](../receipt/README.md)
and two cancellation-enabled verifiers at widths four and eight.

    .tools/receipt/bin/python scripts/benchmark_session.py solidity/out/session

Start all 16 accounts with 100 units. The four receive-only indices
are 3, 4, 6 and 7. Generate fresh account keys, viewing keys and coins.
Each draft references genesis and passes an isolated read-only call.
The short list is [1, 2, 3, 4]. The wide list is [0, 1, 2, 3, 4, 5, 6, 7].

| Packet | Payer | Recipient | Amount | List |
|---|---:|---:|---:|---|
| pay | 1 | 3 | 30 | short |
| change | 1 | 2 | 15 | short |
| wide | 1 | 5 | 15 | wide |
| cancel | 1 | 4 (dummy) | 0 | short |
| other | 2 | 6 | 10 | wide |

The outbox accepts pay, change and cancel on one version and refuses
wide. The pinned schedules use pay, change, cancel and other. A control
bypasses that policy and substitutes wide for change. Restore genesis
for each of the 24 permutations per policy. Repeat the first packet
after all four calls. This gives 48 schedules using five pre-issued
packets. The experiment tests ordering and retries with fixed requests.

The disclosures.csv file lists all 14 passive slots opened before
settlement, including a credit of 30 for pay and 10 for other.
The session.csv file compares the private live-version decision, a
public predictor using only labels and handles, and the EVM status.
All 240 decisions agree. Exactly two calls settle per schedule.
The passive_balance field is the sum of live balances of the four
receive-only accounts, initially 400. Check each wallet opening,
version and checkpoint against the private ledger after each call.
Only identical successful transitions with the same packet and both
roots reuse a prior wallet check. Reruns change the roots with fresh
keys and coins. Compare their equality pattern and all other columns.
