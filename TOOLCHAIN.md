# Reproducible toolchain

The implementation pins a compiler/backend pair from Barretenberg's official
Noir compatibility map.

| Component | Version |
|---|---|
| Noir / Nargo | `1.0.0-beta.22` |
| noirc commit | `c57152f91260ecdb9faad4efc20abb14b6d2ece7` |
| Barretenberg | `5.0.0-nightly.20260522` |
| Proof system | UltraHonk |
| Foundry | `1.7.1` (`4072e48705af9d93e3c0f6e29e93b5e9a40caed8`) |
| Solidity | `0.8.27` |
| Local EVM revision | Cancun |
| Lean | `4.36.0`, pinned by `lean/lean-toolchain` |

The bootstrap scripts install these tools under `.tools`,
verify the Foundry release checksum, and do not modify the user's shell
profile or global toolchain.

## Anonymous Zether comparison only

The additional benchmark uses Node.js 26.12.1 and npm 11.20.0 in the
recorded run. Its lockfile pins solc-js 0.7.0 and the upstream proof
dependencies. The runner uses Git and npm in a temporary directory.
See [reproduction details](benchmarks/anonymous-zether/README.md).
