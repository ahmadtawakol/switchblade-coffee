#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
archive="${1:-dist/preview/Coffee-Installer-macOS-preview.zip}"
temp="$(mktemp -d "${TMPDIR:-/private/tmp}/coffee-review.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
/usr/bin/ditto -x -k "$archive" "$temp"
app="$temp/Coffee Installer.app"
helper="$app/Contents/Helpers/CoffeeHelper"
/usr/bin/codesign -vv --strict --deep "$app"
/usr/bin/codesign -vv --strict "$helper"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
for bin in "$app/Contents/MacOS/CoffeeInstaller" "$helper"; do
    /usr/bin/lipo -verify_arch arm64 "$bin"
    if /usr/bin/otool -L "$bin" | tail -n +2 | grep -vE '^[[:space:]]*(/usr/lib/|/System/Library/)'; then
        echo 'Unexpected runtime dependency' >&2; exit 1
    fi
done
cli="$app/Contents/MacOS/CoffeeInstaller"
"$cli" --help | grep -Fq -- '--setup --helper on|off --updates on|off'
if "$cli" --setup --helper on >"$temp/incomplete" 2>&1; then exit 1; fi
grep -Fq -- '--setup --helper' "$temp/incomplete"
if SWITCHBLADE_HOME="$temp/custom" "$cli" --setup --helper off --updates off >"$temp/profile" 2>&1; then exit 1; fi
grep -Fq 'default Switchblade profile' "$temp/profile"
echo 'Packaged setup command, explicit choices and profile guard passed.'
/usr/bin/xcrun swiftc -swift-version 5 -O -warnings-as-errors installer/CoffeeInstaller.swift installer/LocalPair.swift installer/SetupPlan.swift installer/UpdateStore.swift installer/InstallerCleanup.swift installer/SetupCommand.swift installer/ReleaseFeed.swift tests/installer/main.swift -o "$temp/installer-test"
PATH=/no-tools DEVELOPER_DIR=/no-developer-tools "$temp/installer-test" "$app"
