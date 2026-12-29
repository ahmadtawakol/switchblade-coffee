#!/bin/bash
# Same extension installer as the GitHub path after its two asset downloads.
set -euo pipefail
cd "$(dirname "$0")/.."
sb=/Applications/Switchblade.app/Contents/MacOS/switchblade
scratch="$(mktemp -d "${TMPDIR:-/private/tmp}/coffee-basic-test.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
export SWITCHBLADE_HOME="$scratch/profile"
unset SWITCHBLADE_CONTROL_SOCK
mkdir -p "$SWITCHBLADE_HOME/config" "$scratch/release"
cp basic/plugin.wasm basic/switchblade.toml "$scratch/release/"
"$sb" ext install "$scratch/release" --yes
dir="$SWITCHBLADE_HOME/config/extensions/coffee"
cmp "$dir/switchblade.toml" basic/switchblade.toml
cmp "$dir/plugin.wasm" basic/plugin.wasm
"$sb" ext list --json | python3 -c '
import json,sys
commands=[c["key"] for c in json.load(sys.stdin)["data"]["commands"] if c["pack"]=="coffee"]
if sorted(commands) != ["ext:coffee/status", "ext:coffee/toggle"]:
    raise SystemExit("Unexpected Coffee commands in the clean profile.")
print("Basic exposes only", *commands)
'
"$sb" ext remove coffee
test ! -e "$dir"
