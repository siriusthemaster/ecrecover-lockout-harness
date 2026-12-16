#!/usr/bin/env bash
# Forwarder and vouch case: a relayer contract that verifies a signed withdrawal with ecrecover, then pulls the token
# (EIP-2612 permit, Permit2 or a 7702 delegate), for each payer state, plus relayable vouch() rows. READ ONLY: every cell
# is one eth_call with state overrides against hegota-devnet-0, at a block pinned by hash.
# Clones the public siriusthemaster/eph-relay at the pinned commit into ./work (not committed), overlays ./overlay,
# builds, runs the matrix and writes RESULTS.md and RESULTS.json next to this file.
# Usage: cases/forwarder-vouch/run.sh [--block-hash H | --block N] [--rpc URL]   (or ./run.sh --forwarder from the root)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
BASE=8090a18f859df4adc05482e9eb0aaf830e5af241
WORK="$HERE/work"
export PATH="$HOME/.foundry/bin:$PATH"
export FORGE="${FORGE:-$(command -v forge)}"

[ -d "$WORK/.git" ] || git clone -q https://github.com/siriusthemaster/eph-relay.git "$WORK"
cd "$WORK"
git checkout -q "$BASE"
git submodule update --init --recursive -q
cp -r "$HERE/overlay/." "$WORK/"
"$FORGE" build >/dev/null
cd client
npm ci --silent
npx tsx devnet/matrix.mjs "$@" --out "$HERE/RESULTS.md" >/dev/null
echo "wrote $HERE/RESULTS.md and RESULTS.json"
