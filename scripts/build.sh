#!/bin/bash
# Build from source using Switchblade's own pinned SDK and toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SWITCHBLADE_REPO:?Set SWITCHBLADE_REPO to the absolute path of the Switchblade source checkout}"
command -v wasm-ld >/dev/null || { echo 'Put wasm-ld on PATH first.' >&2; exit 1; }
bash "$SWITCHBLADE_REPO/scripts/build-plugin.sh" "$PWD/basic"
bash "$SWITCHBLADE_REPO/scripts/build-plugin.sh" "$PWD/plugin"
/Applications/Switchblade.app/Contents/MacOS/switchblade ext validate "$PWD/basic"
python3 scripts/install.py check
