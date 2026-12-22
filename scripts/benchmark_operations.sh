#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
forge="$tool_root/foundry/forge"
cast="$tool_root/foundry/cast"
anvil="$tool_root/foundry/anvil"
fixture_root="$implementation_dir/solidity/fixtures"
output_dir="${PERC20_BENCHMARK_OUTPUT:-$implementation_dir/solidity/out/operation-benchmark}"
anvil_port=${PERC20_ANVIL_PORT:-18549}

if [[ ! -x "$forge" ]] || [[ ! -x "$cast" ]] || [[ ! -x "$anvil" ]]; then
  "$script_dir/bootstrap_foundry.sh"
fi
if [[ "${PERC20_USE_PREGENERATED_FIXTURES:-0}" != 1 ]]; then
  "$script_dir/generate_operation_fixtures.sh"
fi

mkdir -p "$output_dir"
anvil_log="$output_dir/anvil.log"
"$anvil" --host 127.0.0.1 --port "$anvil_port" --chain-id 31337 --hardfork cancun --silent \
  > "$anvil_log" 2>&1 &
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

deployer_key='0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'
fixed_adapter='0x0000000000000000000000000000000000001234'
sender='0x0000000000000000000000000000000000001111'
receiver='0x0000000000000000000000000000000000002222'

key_1_x='0x0e602b9dd6a3e8d039a17f069add3f9c2a187a8f629a1de60a33a8067b9b2842'
key_1_y='0x14cc8e83df1b5cbb163bd2c94005cb0707fe570def5a165242b1c1419cb014cb'
key_2_x='0x0e87adeb447dd2a5c34d77b6af4648f7357151a8f5683fc62f950761ff19f2ad'
key_2_y='0x2e4b8be963c19942c29c22a922bef82b414e0454cab4cda2b8365b8676e8cd61'
bound_r_x='0x17e6386beac25fd11573fe37404e61d754a91ee7722dbd0c1c7fff157ed56573'
bound_r_y='0x2be1ab9ccce96a8deeb82e85a35cc26804269db7ea57bc0e0afa3b835dfcff73'
bound_s_x='0x13bc065d9a3ea6c5a58df8b3f5558710a5dac0697dfd0902e67aa7647c8a3c79'
bound_s_y='0x1c119b74349ee25a95c15dd157fa2636fb3c7d81ab73dd0a964dd3d9f639d7a7'

FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" build --root "$implementation_dir" --skip test
verifier_deploy=$(FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" create \
  noir/tricipher/target/evm/TriCipherVerifier.sol:HonkVerifier \
  --root "$implementation_dir" \
  --rpc-url "$rpc_url" \
  --private-key "$deployer_key" \
  --broadcast \
  --json \
  --use 0.8.27 \
  --optimize \
  --optimizer-runs 200)
verifier_address=$(printf '%s\n' "$verifier_deploy" | sed -n 's/.*"deployedTo": "\([^"]*\)".*/\1/p')
[[ -n "$verifier_address" ]]

adapter_deploy=$(FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" create \
  solidity/src/PERC20OperationAdapter.sol:PERC20OperationAdapter \
  --root "$implementation_dir" \
  --rpc-url "$rpc_url" \
  --private-key "$deployer_key" \
  --broadcast \
  --json \
  --constructor-args \
    "$verifier_address" \
    '0x0000000000000000000000000000000000000000' \
    '(0,0)' \
    '((0,0),(0,0))' \
    "${PERC20_HISTORY_CAPACITY:-4}")
template_address=$(printf '%s\n' "$adapter_deploy" | sed -n 's/.*"deployedTo": "\([^"]*\)".*/\1/p')
[[ -n "$template_address" ]]

runtime_code=$("$cast" code "$template_address" --rpc-url "$rpc_url")
runtime_bytecode_bytes=$(((${#runtime_code} - 2) / 2))
"$cast" rpc anvil_setCode "$fixed_adapter" "$runtime_code" --rpc-url "$rpc_url" >/dev/null

"$cast" send "$fixed_adapter" \
  'initializeGenesis(address,(uint256,uint256),((uint256,uint256),(uint256,uint256)))' \
  "$sender" \
  "($key_1_x,$key_1_y)" \
  "(($bound_r_x,$bound_r_y),($bound_s_x,$bound_s_y))" \
  --rpc-url "$rpc_url" \
  --private-key "$deployer_key" >/dev/null

for account in "$sender" "$receiver"; do
  "$cast" rpc anvil_impersonateAccount "$account" --rpc-url "$rpc_url" >/dev/null
  "$cast" rpc anvil_setBalance "$account" 0x56BC75E2D63100000 --rpc-url "$rpc_url" >/dev/null
done
"$cast" send "$fixed_adapter" \
  'register((uint256,uint256))' \
  "($key_2_x,$key_2_y)" \
  --rpc-url "$rpc_url" \
  --from "$receiver" \
  --unlocked >/dev/null

results="$output_dir/operation_gas.csv"
printf 'operation,calldata_bytes,zero_bytes,nonzero_bytes,intrinsic_gas,transaction_gas,execution_gas\n' \
  > "$results"

measure_operation() {
  local operation=$1
  local signature=$2
  local counterparty=$3
  local caller=$4
  local proof_hex
  local public_inputs
  local calldata
  local receipt
  local gas_hex
  local gas_used
  local counts
  local zero_bytes
  local nonzero_bytes
  local calldata_bytes
  local intrinsic_gas
  local execution_gas

  proof_hex=$(xxd -p -c 100000 "$fixture_root/$operation/proof")
  public_inputs=$(xxd -p -c 32 "$fixture_root/$operation/public_inputs" \
    | sed 's/^/0x/' \
    | paste -sd, - \
    | awk '{print "[" $0 "]"}')
  calldata=$("$cast" calldata "$signature" "$counterparty" "0x$proof_hex" "$public_inputs")
  receipt=$("$cast" send "$fixed_adapter" \
    "$signature" "$counterparty" "0x$proof_hex" "$public_inputs" \
    --rpc-url "$rpc_url" \
    --from "$caller" \
    --unlocked \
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
  printf '%s,%s,%s,%s,%s,%s,%s\n' \
    "$operation" "$calldata_bytes" "$zero_bytes" "$nonzero_bytes" \
    "$intrinsic_gas" "$gas_used" "$execution_gas" | tee -a "$results"
}

if [[ "${PERC20_WINDOW_SEQUENCE:-0}" == 1 ]]; then
  selector=$("$cast" sig 'BoundNotAdmissible()')
  held_proof=$(xxd -p -c 100000 "$fixture_root/window/spend_01/proof")
  held_inputs=$(xxd -p -c 32 "$fixture_root/window/spend_01/public_inputs" \
    | sed 's/^/0x/' | paste -sd, - | awk '{print "[" $0 "]"}')
  survival="$output_dir/window_survival.csv"
  printf 'intervening_credits,accepted
' > "$survival"
  for step in {1..32}; do
    printf -v fixture 'window/credit_%02d' "$step"
    measure_operation "$fixture" 'transfer(address,bytes,bytes32[])' "$receiver" "$sender"
    if result=$("$cast" call "$fixed_adapter" 'transfer(address,bytes,bytes32[])(bool)' \
      "$sender" "0x$held_proof" "$held_inputs" --from "$receiver" --rpc-url "$rpc_url" 2>&1); then
      [[ "$result" == true ]]
      accepted=1
    elif [[ "$result" == *"$selector"* || "$result" == *BoundNotAdmissible* ]]; then
      accepted=0
    else
      printf '%s
' "$result" >&2
      exit 1
    fi
    printf '%s,%s
' "$((step - 1))" "$accepted" >> "$survival"
  done
  history_mapping=$("$forge" inspect PERC20OperationAdapter storageLayout --json --root "$implementation_dir" \
    | python3 -c 'import json,sys; print(next(e["slot"] for e in json.load(sys.stdin)["storage"] if e["label"] == "balanceHistory"))')
  storage="$output_dir/history_storage.csv"
  printf 'account,index,commitment\n' > "$storage"
  for account in "$sender" "$receiver"; do
    outer_slot=$("$cast" index address "$account" "$history_mapping")
    for index in {0..32}; do
      slot=$("$cast" index uint64 "$index" "$outer_slot")
      commitment=$("$cast" storage "$fixed_adapter" "$slot" --rpc-url "$rpc_url")
      printf '%s,%s,%s\n' "$account" "$index" "$commitment" >> "$storage"
    done
  done
  measure_operation window/spend_32 'transfer(address,bytes,bytes32[])' "$sender" "$receiver"
  exit
fi

baseline_snapshot=$("$cast" rpc evm_snapshot --rpc-url "$rpc_url" | tr -d '"')
measure_operation transfer 'transfer(address,bytes,bytes32[])' "$receiver" "$sender"
"$cast" rpc evm_revert "$baseline_snapshot" --rpc-url "$rpc_url" >/dev/null

measure_operation approve 'approve(address,bytes,bytes32[])' "$receiver" "$sender"
measure_operation transfer_from 'transferFrom(address,bytes,bytes32[])' "$sender" "$receiver"

summary="$output_dir/summary.txt"
{
  printf 'chain_id=31337\n'
  printf 'evm_revision=cancun\n'
  printf 'history_capacity=%s\n' "${PERC20_HISTORY_CAPACITY:-4}"
  printf 'adapter_runtime_bytecode_bytes=%s\n' "$runtime_bytecode_bytes"
  tail -n +2 "$results"
} | tee "$summary"
