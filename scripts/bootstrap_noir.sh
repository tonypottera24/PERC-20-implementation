#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
nargo_root="$tool_root/nargo"
bb_root="$tool_root/bb"
noir_version='1.0.0-beta.22'
bb_version='5.0.0-nightly.20260522'

mkdir -p "$nargo_root/bin" "$bb_root"

if [[ ! -x "$nargo_root/bin/noirup" ]]; then
  curl -fsSL \
    'https://github.com/noir-lang/noirup/releases/latest/download/noirup' \
    -o "$nargo_root/bin/noirup"
  chmod +x "$nargo_root/bin/noirup"
fi

if [[ ! -x "$nargo_root/bin/nargo" ]] || \
   [[ $("$nargo_root/bin/nargo" --version) != *"$noir_version"* ]]; then
  NARGO_HOME="$nargo_root" "$nargo_root/bin/noirup" --version "$noir_version"
fi

if [[ ! -x "$tool_root/bbup" ]]; then
  curl -fsSL \
    'https://raw.githubusercontent.com/AztecProtocol/aztec-packages/next/barretenberg/bbup/bbup' \
    -o "$tool_root/bbup"
  chmod +x "$tool_root/bbup"
fi

if [[ ! -x "$bb_root/bb" ]] || \
   [[ $("$bb_root/bb" --version) != "$bb_version" ]]; then
  BB_PATH="$bb_root" "$tool_root/bbup" \
    --version "$bb_version" --no-modify-path
fi

"$nargo_root/bin/nargo" --version
"$bb_root/bb" --version

