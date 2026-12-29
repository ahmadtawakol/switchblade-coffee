#!/bin/bash
# Run only after Apple accepts the Developer ID build. No GitHub writes.
set -euo pipefail
cd "$(dirname "$0")/.."
archive=dist/release/Coffee-Installer-for-notarization.zip
test -f "$archive" || { echo "Missing signed release build." >&2; exit 1; }
temp="$(mktemp -d "${TMPDIR:-/private/tmp}/coffee-release.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
/usr/bin/ditto -x -k "$archive" "$temp"
app="$temp/Coffee Installer.app"
for code in "$app" "$app/Contents/Helpers/CoffeeHelper"; do
    sig=$(/usr/bin/codesign -dvvv "$code" 2>&1)
    grep -q '^Authority=Developer ID Application:' <<<"$sig"
    grep -q '^Timestamp=' <<<"$sig"
done
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
basic="$app/Contents/Resources/basic"
grep -Fq "version = \"$version\"" "$basic/switchblade.toml"
/Applications/Switchblade.app/Contents/MacOS/switchblade ext validate "$basic"
/usr/bin/xcrun stapler staple "$app"
/usr/bin/xcrun stapler validate "$app"
/usr/bin/codesign --verify --strict --deep "$app"
/usr/sbin/spctl --assess --type execute --verbose=2 "$app"
name=Coffee-Installer-macOS.zip
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$temp/$name"
bash scripts/test-installer.sh "$temp/$name"
bash scripts/test-feed.sh "$temp/$name" release
mkdir -p dist/public
mv "$temp/$name" "dist/public/$name"
cp "$basic/switchblade.toml" "$basic/plugin.wasm" dist/public/
(cd dist/public && /usr/bin/shasum -a 256 "$name" switchblade.toml plugin.wasm > SHA256SUMS)
echo "Release assets verified in dist/public. Nothing was published."
