#!/bin/bash
# Produces a self-contained installer. Only the maintainer needs a compiler.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
variant="${1:-preview}"
case "$variant" in
  preview) identity="-"; clock="--timestamp=none";;
  release)
    : "${COFFEE_SIGN_IDENTITY:?Set the full Developer ID Application identity for a release build}"
    [[ "$COFFEE_SIGN_IDENTITY" == "Developer ID Application: "* ]] || exit 2
    identity="$COFFEE_SIGN_IDENTITY"; clock="--timestamp";;
  *) echo "Usage: bash scripts/build-installer.sh [preview|release]" >&2; exit 2;;
esac
test -f basic/plugin.wasm && test -f plugin/plugin.wasm || { echo 'Build the WebAssembly plugin with bash scripts/build.sh first.' >&2; exit 1; }
(cd scripts && python3 -B -c 'import install; install.template()')
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw installer/Info.plist)
grep -Fq "version = \"$version+off\"" plugin/switchblade.toml
grep -Fq "version = \"$version\"" basic/switchblade.toml
/Applications/Switchblade.app/Contents/MacOS/switchblade ext validate "$root/basic"
/Applications/Switchblade.app/Contents/MacOS/switchblade ext validate "$root/plugin"
build="$(mktemp -d "${TMPDIR:-/private/tmp}/coffee-installer.XXXXXXXX")"
trap 'rm -rf "$build"' EXIT
app="$build/Coffee Installer.app"
contents="$app/Contents"
resources="$contents/Resources"
helper="$contents/Helpers/CoffeeHelper"
mkdir -p "$resources/basic" "$contents/MacOS" "$contents/Helpers" "$resources/plugin" "$resources/Licenses"
export COPYFILE_DISABLE=1
cp -X installer/Info.plist "$contents/"
cp -X basic/plugin.wasm basic/switchblade.toml "$resources/basic/"
cp -X plugin/plugin.wasm plugin/switchblade.toml "$resources/plugin/"
cp -X LICENSE docs/ANOMALY-LICENSE.txt docs/UNICODE-LICENSE.txt docs/THIRD_PARTY.md "$resources/Licenses/"
cp -X docs/PRIVACY.md "$resources/"
/usr/bin/xcrun swift scripts/installer-icon.swift "$build/Coffee.iconset"
/usr/bin/iconutil -c icns -o "$resources/Coffee.icns" "$build/Coffee.iconset"
flags=(-swift-version 5 -target arm64-apple-macosx15.0 -O -warnings-as-errors -file-prefix-map "$root=.")
/usr/bin/xcrun --sdk macosx swiftc "${flags[@]}" helper/*.swift installer/{CoffeeInstaller,LocalPair,ReleaseFeed,SetupPlan,UpdateStore}.swift -o "$helper"
/usr/bin/xcrun --sdk macosx swiftc "${flags[@]}" -parse-as-library installer/*.swift -o "$contents/MacOS/CoffeeInstaller"
/usr/bin/codesign --force --options runtime "$clock" --sign "$identity" --identifier com.ahmadtawakol.switchblade-coffee.helper "$helper"
/usr/bin/codesign --force --options runtime "$clock" --sign "$identity" "$app"
/usr/bin/codesign --verify --strict --deep "$app"
/usr/bin/codesign --verify --strict "$helper"
if [[ "$variant" == release ]]; then
    for code in "$helper" "$app"; do
        sig=$(/usr/bin/codesign -dvvv "$code" 2>&1)
        grep -q '^Authority=Developer ID Application:' <<<"$sig"
        grep -q '^Timestamp=' <<<"$sig"
    done
fi
target="dist/$variant"
mkdir -p "$target"
if [[ "$variant" == preview ]]; then
    zipname="Coffee-Installer-macOS-preview.zip"
else
    zipname="Coffee-Installer-for-notarization.zip"
fi
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$build/$zipname"
mv "$build/$zipname" "$target/$zipname"
(cd "$target" && /usr/bin/shasum -a 256 "$zipname" > "$zipname.sha256")
if [[ "$variant" == preview ]]; then
    mkdir -p "$target/coffee"
    cp basic/switchblade.toml basic/plugin.wasm "$target/coffee/"
    (cd "$target" && /usr/bin/shasum -a 256 "$zipname" coffee/switchblade.toml coffee/plugin.wasm > SHA256SUMS)
fi
echo "Built $target/$zipname"
