#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
nargo="$tool_root/nargo/bin/nargo"
bb="$tool_root/bb/bb"
project_dir="$implementation_dir/noir/encrypted_leq"

if [[ ! -x "$nargo" ]] || [[ ! -x "$bb" ]]; then
  "$script_dir/bootstrap_noir.sh"
fi

cd "$project_dir"
"$nargo" compile
"$nargo" execute --force
"$bb" prove \
  -b target/perc20_encrypted_leq.json \
  -w target/perc20_encrypted_leq.gz \
  -o target/evm \
  -t evm \
  --write_vk \
  --verify
"$bb" verify \
  -p target/evm/proof \
  -k target/evm/vk \
  -i target/evm/public_inputs \
  -t evm
"$bb" write_solidity_verifier \
  -k target/evm/vk \
  -o target/evm/EncryptedLeqVerifier.sol \
  -t evm \
  --optimized

wc -c \
  target/evm/proof \
  target/evm/public_inputs \
  target/evm/vk \
  target/evm/vk_hash \
  target/evm/EncryptedLeqVerifier.sol

