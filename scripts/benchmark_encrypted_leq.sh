#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
nargo="$tool_root/nargo/bin/nargo"
bb="$tool_root/bb/bb"
forge="$tool_root/foundry/forge"
cast="$tool_root/foundry/cast"
anvil="$tool_root/foundry/anvil"
project_dir="$implementation_dir/noir/encrypted_leq"
runs=${PERC20_BENCHMARK_RUNS:-30}
anvil_port=${PERC20_ANVIL_PORT:-18547}

if [[ ! "$runs" =~ ^[1-9][0-9]*$ ]]; then
  printf 'PERC20_BENCHMARK_RUNS must be a positive integer\n' >&2
  exit 1
fi

if [[ ! -x "$nargo" ]] || [[ ! -x "$bb" ]]; then
  "$script_dir/bootstrap_noir.sh"
fi
if [[ ! -x "$forge" ]] || [[ ! -x "$cast" ]] || [[ ! -x "$anvil" ]]; then
  "$script_dir/bootstrap_foundry.sh"
fi

cd "$project_dir"
"$nargo" compile

witness_timings=target/witness_timings.csv
printf 'run,seconds\n' > "$witness_timings"
for ((run = 1; run <= runs; ++run)); do
  start=$(perl -MTime::HiRes=time -e 'printf "%.9f\n", time')
  "$nargo" execute --force > "target/witness_${run}.log" 2>&1
  finish=$(perl -MTime::HiRes=time -e 'printf "%.9f\n", time')
  elapsed=$(awk -v start="$start" -v finish="$finish" 'BEGIN {printf "%.6f", finish-start}')
  printf '%s,%s\n' "$run" "$elapsed" | tee -a "$witness_timings"
done

"$bb" gates \
  -b target/perc20_encrypted_leq.json \
  -t evm \
  --include_gates_per_opcode | tee target/benchmark_gates.txt
"$bb" write_vk \
  -b target/perc20_encrypted_leq.json \
  -o target/evm \
  -t evm

timings=target/prove_timings.csv
printf 'run,seconds\n' > "$timings"
for ((run = 1; run <= runs; ++run)); do
  start=$(perl -MTime::HiRes=time -e 'printf "%.9f\n", time')
  "$bb" prove \
    -b target/perc20_encrypted_leq.json \
    -w target/perc20_encrypted_leq.gz \
    -k target/evm/vk \
    -o target/evm \
    -t evm > "target/prove_${run}.log" 2>&1
  finish=$(perl -MTime::HiRes=time -e 'printf "%.9f\n", time')
  elapsed=$(awk -v start="$start" -v finish="$finish" 'BEGIN {printf "%.6f", finish-start}')
  printf '%s,%s\n' "$run" "$elapsed" | tee -a "$timings"
done

verify_timings=target/verify_timings.csv
printf 'run,seconds\n' > "$verify_timings"
for ((run = 1; run <= runs; ++run)); do
  start=$(perl -MTime::HiRes=time -e 'printf "%.9f\n", time')
  "$bb" verify \
    -p target/evm/proof \
    -k target/evm/vk \
    -i target/evm/public_inputs \
    -t evm > "target/verify_${run}.log" 2>&1
  finish=$(perl -MTime::HiRes=time -e 'printf "%.9f\n", time')
  elapsed=$(awk -v start="$start" -v finish="$finish" 'BEGIN {printf "%.6f", finish-start}')
  printf '%s,%s\n' "$run" "$elapsed" | tee -a "$verify_timings"
done

"$bb" write_solidity_verifier \
  -k target/evm/vk \
  -o target/evm/EncryptedLeqVerifier.sol \
  -t evm \
  --optimized

summarize_timings() {
  local timing_file=$1
  local mean_and_sd
  local median

  mean_and_sd=$(awk -F, '
    NR > 1 {x[++n] = $2; sum += $2; sumsq += $2 * $2}
    END {
      mean = sum / n;
      variance = n > 1 ? (sumsq - sum * sum / n) / (n - 1) : 0;
      printf "%.6f %.6f", mean, sqrt(variance)
    }
  ' "$timing_file")
  median=$(tail -n +2 "$timing_file" | cut -d, -f2 | sort -n | awk '
    {values[NR] = $1}
    END {
      if (NR % 2) printf "%.6f", values[(NR + 1) / 2];
      else printf "%.6f", (values[NR / 2] + values[NR / 2 + 1]) / 2;
    }
  ')
  printf '%s %s %s\n' "${mean_and_sd%% *}" "$median" "${mean_and_sd##* }"
}

witness_stats=$(summarize_timings "$witness_timings")
prove_stats=$(summarize_timings "$timings")
verify_stats=$(summarize_timings "$verify_timings")

FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" test \
  --root "$implementation_dir" \
  --match-contract EncryptedLeqVerifierTest \
  -vv
FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" build \
  --root "$implementation_dir" \
  --sizes

anvil_log="$project_dir/target/anvil.log"
"$anvil" --host 127.0.0.1 --port "$anvil_port" --hardfork cancun --silent > "$anvil_log" 2>&1 &
anvil_pid=$!
cleanup() {
  kill "$anvil_pid" >/dev/null 2>&1 || true
  wait "$anvil_pid" >/dev/null 2>&1 || true
}
trap cleanup EXIT

rpc_url="http://127.0.0.1:$anvil_port"
for _ in {1..50}; do
  if "$cast" block-number --rpc-url "$rpc_url" >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done
"$cast" block-number --rpc-url "$rpc_url" >/dev/null

private_key='0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'
sender='0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266'
deploy_output=$(FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" create \
  noir/encrypted_leq/target/evm/EncryptedLeqVerifier.sol:HonkVerifier \
  --root "$implementation_dir" \
  --rpc-url "$rpc_url" \
  --private-key "$private_key" \
  --broadcast \
  --json \
  --use 0.8.27 \
  --optimize \
  --optimizer-runs 200)
verifier_address=$(printf '%s\n' "$deploy_output" | sed -n 's/.*"deployedTo": "\([^"]*\)".*/\1/p')
[[ -n "$verifier_address" ]]

proof_hex=$(xxd -p -c 100000 target/evm/proof)
public_inputs=$(xxd -p -c 32 target/evm/public_inputs | sed 's/^/0x/' | paste -sd, - | awk '{print "[" $0 "]"}')
calldata=$("$cast" calldata 'verify(bytes,bytes32[])' "0x$proof_hex" "$public_inputs")
verify_result=$("$cast" call "$verifier_address" \
  'verify(bytes,bytes32[])' "0x$proof_hex" "$public_inputs" \
  --rpc-url "$rpc_url")
[[ "$verify_result" == 0x0000000000000000000000000000000000000000000000000000000000000001 ]]

receipt=$("$cast" send "$verifier_address" \
  'verify(bytes,bytes32[])' "0x$proof_hex" "$public_inputs" \
  --rpc-url "$rpc_url" \
  --private-key "$private_key" \
  --json)
gas_hex=$(printf '%s\n' "$receipt" | sed -n 's/.*"gasUsed":"\([^"]*\)".*/\1/p')
gas_used=$("$cast" to-dec "$gas_hex")
counts=$(printf '%s' "${calldata#0x}" | xxd -r -p | od -v -An -tu1 | awk '
  {for (i = 1; i <= NF; ++i) {if ($i == 0) ++zero; else ++nonzero}}
  END {print zero, nonzero}
')
zero_bytes=${counts%% *}
nonzero_bytes=${counts##* }
calldata_bytes=$((zero_bytes + nonzero_bytes))
intrinsic_gas=$((21000 + zero_bytes * 4 + nonzero_bytes * 16))
execution_gas=$((gas_used - intrinsic_gas))

proof_bytes=$(wc -c < target/evm/proof | tr -d ' ')
public_input_bytes=$(wc -c < target/evm/public_inputs | tr -d ' ')
vk_bytes=$(wc -c < target/evm/vk | tr -d ' ')
summary=target/benchmark_summary.txt
printf '%s\n' \
  "runs=$runs" \
  "mean_witness_seconds=$(awk '{print $1}' <<< "$witness_stats")" \
  "median_witness_seconds=$(awk '{print $2}' <<< "$witness_stats")" \
  "sample_sd_witness_seconds=$(awk '{print $3}' <<< "$witness_stats")" \
  "mean_prove_seconds=$(awk '{print $1}' <<< "$prove_stats")" \
  "median_prove_seconds=$(awk '{print $2}' <<< "$prove_stats")" \
  "sample_sd_prove_seconds=$(awk '{print $3}' <<< "$prove_stats")" \
  "mean_verify_seconds=$(awk '{print $1}' <<< "$verify_stats")" \
  "median_verify_seconds=$(awk '{print $2}' <<< "$verify_stats")" \
  "sample_sd_verify_seconds=$(awk '{print $3}' <<< "$verify_stats")" \
  "proof_bytes=$proof_bytes" \
  "public_input_bytes=$public_input_bytes" \
  "vk_bytes=$vk_bytes" \
  "calldata_bytes=$calldata_bytes" \
  "transaction_gas=$gas_used" \
  "intrinsic_gas=$intrinsic_gas" \
  "verifier_execution_gas=$execution_gas" | tee "$summary"
