#!/usr/bin/env bash
# VOUCH precompile variant (EIPs PR 12949), local model. Usage: cases/vouch-precompile/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
export PATH="$HOME/.foundry/bin:$PATH"
FOUNDRY_PROFILE=vouch forge test -vv
