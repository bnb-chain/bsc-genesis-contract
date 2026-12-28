#!/usr/bin/env bash
# Use the published Safe artifacts only for integration tests. No install or project dependency.
set -euo pipefail
cd "$(dirname "$0")/.."

fixtures=out/quiet-mode-safe
mkdir -p "$fixtures"
archive=safe-contracts-1.4.1.tgz
if [[ ! -f "$fixtures/$archive" ]]; then
    curl -fsSL --retry 2 "https://registry.npmjs.org/@safe-global/safe-contracts/-/$archive" -o "$fixtures/$archive"
fi
checksum=7cfd637b0cb04b0b089e2334e0db2a3f255114a3cc02e8ab0b77ed03f4c0e17dd9739127c10a7f5022545363cbff7effcff8cca3c514689fa99c535698c53b75
echo "$checksum  $fixtures/$archive" | shasum -a 512 --check
for contract in Safe SafeL2 proxies/SafeProxy handler/CompatibilityFallbackHandler; do
    name=${contract##*/}
    tar -xOf "$fixtures/$archive" "package/build/artifacts/contracts/$contract.sol/$name.json" > "$fixtures/$name.json"
done

node --test scripts/check-quiet-mode-safe.test.js
forge fmt --check contracts/QuietModeController.sol test/QuietMode.t.sol test/QuietModeSafe.t.sol
# Exercise the controller runtime embedded by Parlia without changing the other contracts' build.
QUIET_MODE_SAFE_TEST=true forge test --match-path 'test/QuietMode*.t.sol' \
    --evm-version paris --no-metadata --out out/quietmode --cache-path cache/quietmode
