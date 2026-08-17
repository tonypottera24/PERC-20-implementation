#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
nargo="$tool_root/nargo/bin/nargo"
project_dir="$implementation_dir/noir/encrypted_leq"

if [[ ! -x "$nargo" ]]; then
  "$script_dir/bootstrap_noir.sh"
fi

cd "$project_dir"
"$nargo" fmt --check
"$nargo" check
"$nargo" test
"$nargo" compile
