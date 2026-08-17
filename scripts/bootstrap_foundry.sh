#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
implementation_dir=$(cd -- "$script_dir/.." && pwd)
tool_root=${PERC20_NOIR_TOOL_ROOT:-"$implementation_dir/.tools"}
foundry_root="$tool_root/foundry"
foundry_version='1.7.1'

if [[ -x "$foundry_root/forge" ]] && \
   [[ $("$foundry_root/forge" --version) == *"Version: $foundry_version"* ]]; then
  "$foundry_root/forge" --version
  exit 0
fi

case "$(uname -s)-$(uname -m)" in
  Darwin-arm64) platform='darwin_arm64' ;;
  Darwin-x86_64) platform='darwin_amd64' ;;
  Linux-aarch64 | Linux-arm64) platform='linux_arm64' ;;
  Linux-x86_64) platform='linux_amd64' ;;
  *)
    printf 'Unsupported Foundry platform: %s-%s\n' "$(uname -s)" "$(uname -m)" >&2
    exit 1
    ;;
esac

archive="foundry_v${foundry_version}_${platform}.tar.gz"
base_url="https://github.com/foundry-rs/foundry/releases/download/v${foundry_version}"
download_dir=$(mktemp -d "${TMPDIR:-/tmp}/perc20-foundry.XXXXXX")
trap 'rm -rf -- "$download_dir"' EXIT

curl -fsSL "$base_url/$archive" -o "$download_dir/$archive"
curl -fsSL "$base_url/${archive%.tar.gz}.sha256" -o "$download_dir/foundry.sha256"

expected=$(awk '{print $1}' "$download_dir/foundry.sha256")
if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "$download_dir/$archive" | awk '{print $1}')
else
  actual=$(shasum -a 256 "$download_dir/$archive" | awk '{print $1}')
fi
[[ "$actual" == "$expected" ]]

mkdir -p "$foundry_root"
tar -xzf "$download_dir/$archive" -C "$foundry_root"
"$foundry_root/forge" --version

