#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
forge="$tool_root/foundry/forge"

if [[ ! -x "$forge" ]]; then
  "$script_dir/bootstrap_foundry.sh"
fi
"$script_dir/generate_operation_fixtures.sh"
python3 "$script_dir/generate_window_fixtures.py"

FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" fmt --root "$implementation_dir" --check
FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" test \
  --root "$implementation_dir" \
  --skip EncryptedLeqVerifier.t.sol \
  --match-contract PERC20OperationAdapterTest \
  -vv
