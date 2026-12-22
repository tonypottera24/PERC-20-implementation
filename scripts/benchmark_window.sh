#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
output_dir=${1:-"$implementation_dir/solidity/out/window-benchmark"}

"$script_dir/generate_operation_fixtures.sh"
python3 "$script_dir/generate_window_fixtures.py"

for capacity in 0 1 4 8 16; do
  PERC20_HISTORY_CAPACITY="$capacity" \
    PERC20_BENCHMARK_OUTPUT="$output_dir/k$capacity" \
    PERC20_WINDOW_SEQUENCE=1 \
    PERC20_USE_PREGENERATED_FIXTURES=1 \
    "$script_dir/benchmark_operations.sh"
done
