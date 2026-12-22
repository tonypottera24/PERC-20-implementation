#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
nargo="$tool_root/nargo/bin/nargo"
bb="$tool_root/bb/bb"
project_dir="$implementation_dir/noir/tricipher"
fixture_root="$implementation_dir/solidity/fixtures"

if [[ $# -gt 1 || ($# -eq 1 && $1 != --verifier-only) ]]; then
  printf 'Usage: %s [--verifier-only]\n' "$0" >&2
  exit 2
fi

if [[ ! -x "$nargo" ]] || [[ ! -x "$bb" ]]; then
  "$script_dir/bootstrap_noir.sh"
fi

cd "$project_dir"
"$nargo" compile
"$bb" write_vk \
  -b target/perc20_tricipher.json \
  -o target/evm \
  -t evm

"$bb" write_solidity_verifier \
  -k target/evm/vk \
  -o target/evm/TriCipherVerifier.sol \
  -t evm \
  --optimized

if [[ $# -eq 1 ]]; then
  exit 0
fi

for operation in transfer approve transfer_from; do
  witness_name="fixture_${operation}"
  output_dir="$fixture_root/$operation"
  mkdir -p "$output_dir"

  "$nargo" execute "$witness_name" \
    --prover-name "Prover_${operation}" \
    --force
  "$bb" prove \
    -b target/perc20_tricipher.json \
    -w "target/${witness_name}.gz" \
    -k target/evm/vk \
    -o "$output_dir" \
    -t evm \
    --verify
done

wc -c \
  "$fixture_root"/transfer/{proof,public_inputs} \
  "$fixture_root"/approve/{proof,public_inputs} \
  "$fixture_root"/transfer_from/{proof,public_inputs}
