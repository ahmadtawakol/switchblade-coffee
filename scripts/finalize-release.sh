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
grep -Fq "/download/v$version/Coffee-Installer-macOS.zip" setup/switchblade.toml
/Applications/Switchblade.app/Contents/MacOS/switchblade ext validate "$PWD/setup"
/usr/bin/xcrun stapler staple "$app"
/usr/bin/xcrun stapler validate "$app"
/usr/bin/codesign --verify --strict --deep "$app"
/usr/sbin/spctl --assess --type execute --verbose=2 "$app"
name=Coffee-Installer-macOS.zip
/usr/bin/ditto -c -k --keepParent "$app" "$temp/$name"
bash scripts/test-installer.sh "$temp/$name"
mkdir -p dist/public
mv "$temp/$name" "dist/public/$name"
cp setup/switchblade.toml dist/public/
(cd dist/public && /usr/bin/shasum -a 256 "$name" switchblade.toml > SHA256SUMS)
echo "Release assets verified in dist/public. Nothing was published."
