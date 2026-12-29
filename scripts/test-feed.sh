#!/bin/bash
# Preview is offline. Optional 'release' mode also requests Gatekeeper assessment.
# No feed requests and no execution of the supplied installer in either mode.
set -euo pipefail
cd "$(dirname "$0")/.."
archive="${1:-dist/preview/Coffee-Installer-macOS-preview.zip}"
mode="${2:-preview}"
[[ "$mode" == preview || "$mode" == release ]] || exit 64
tmp="$(mktemp -d "${TMPDIR:-/private/tmp}/coffee-feed.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
export TMPDIR="$tmp"
/usr/bin/xcrun --sdk macosx swiftc -swift-version 5 -target arm64-apple-macosx15.0 -O \
    -warnings-as-errors -module-cache-path "$tmp/cache" \
    installer/ReleaseFeed.swift tests/feed/main.swift -o "$tmp/test"
"$tmp/test" "$archive" "$tmp" "$mode"
app="$tmp/unpacked/Coffee Installer.app"
/usr/bin/codesign --verify --strict --deep "$app"
if [[ "$mode" == release ]]; then exit 0; fi
# A staple is stored at Contents/CodeResources, separate from _CodeSignature.
# Verify the packaging layout survives a second ditto round trip. The marker
# is a synthetic resource, not evidence of a real notarization.
printf '%s' 'ticket fixture' > "$app/Contents/CodeResources"
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$tmp/roundtrip.zip"
mkdir -m 700 "$tmp/roundtrip"
"$tmp/test" "$tmp/roundtrip.zip" "$tmp/roundtrip" roundtrip
cmp "$app/Contents/CodeResources" "$tmp/roundtrip/unpacked/Coffee Installer.app/Contents/CodeResources"
echo "Preview code seal and ditto ticket-file round trip passed."
