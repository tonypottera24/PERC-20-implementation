#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
forge="$tool_root/foundry/forge"

if [[ ! -x "$forge" ]]; then
  "$script_dir/bootstrap_foundry.sh"
fi
if [[ ! -f "$implementation_dir/solidity/fixtures/transfer/proof" ]]; then
  "$script_dir/generate_operation_fixtures.sh"
fi

FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" fmt --root "$implementation_dir" --check
FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" test \
  --root "$implementation_dir" \
  --match-contract PERC20OperationAdapterTest \
  -vv
