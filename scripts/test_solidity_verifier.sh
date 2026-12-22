#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
forge="$tool_root/foundry/forge"

if [[ ! -x "$forge" ]]; then
  "$script_dir/bootstrap_foundry.sh"
fi

"$script_dir/prove_encrypted_leq.sh"
FOUNDRY_DISABLE_NIGHTLY_WARNING=1 "$forge" test \
  --root "$implementation_dir" \
  --skip TriCipherVerifier.t.sol \
  --skip PERC20OperationAdapter.t.sol \
  --match-contract EncryptedLeqVerifierTest \
  -vv

