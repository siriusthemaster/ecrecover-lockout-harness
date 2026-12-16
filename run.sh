#!/usr/bin/env bash
# One command. Simulated mode runs anywhere (needs Foundry, Node 20+, git). Add --devnet to also run the read only
# devnet mode against hegota-devnet-0 (needs network access to its public RPC, or set DEVNET_RPC).
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.foundry/bin:$PATH"

# ./run.sh --forwarder [--client PATTERN] [--block-hash H]: the forwarder and vouch case (cases/forwarder-vouch), devnet, read only
if [ "${1:-}" = "--forwarder" ]; then exec cases/forwarder-vouch/run.sh "${@:2}"; fi

[ -f lib/forge-std/src/Test.sol ] || git submodule update --init --recursive
npm ci --silent

echo "== simulated mode: 13 fork semantics tests + 7 lockout + 18 Permit2 tests (forge) =="
forge build >/dev/null
forge test
echo
echo "== off chain check of the signatures the tests made (viem, no EVM) =="
node scripts/offchain.mjs out/fixtures/simulated.json

if [ "${1:-}" = "--devnet" ]; then
  echo
  echo "== devnet mode: real client, eth_call with state overrides, read only =="
  node scripts/devnet.mjs "${@:2}"
  echo
  echo "== x402 4741 fixture: revert data per verification path, real client =="
  node scripts/x402-4741.mjs
fi
