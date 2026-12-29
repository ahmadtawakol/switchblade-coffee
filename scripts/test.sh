#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
python3 -O tests/test_install.py
node --test tests/plugin/test.mjs tests/basic/test.mjs

temp_dir="$(mktemp -d "${TMPDIR:-/private/tmp}/coffee-tests.XXXXXXXX")"
trap 'rm -rf "$temp_dir"' EXIT
for suite in engine power; do
    cp "tests/$suite/main.swift" "$temp_dir/main.swift"
    swiftc -swift-version 5 -O helper/Engine.swift "$temp_dir/main.swift" -o "$temp_dir/test"
    "$temp_dir/test"
done
swiftc -swift-version 5 -O helper/Mug.swift tests/mug/main.swift -o "$temp_dir/mug"
"$temp_dir/mug"
swiftc -swift-version 5 -O helper/WidgetClick.swift tests/widget/main.swift -o "$temp_dir/widget"
"$temp_dir/widget"
swiftc -swift-version 5 -O -warnings-as-errors helper/ManualUpdates.swift installer/{CoffeeInstaller,LocalPair,ReleaseFeed,SetupPlan,UpdateStore}.swift tests/manual/main.swift -o "$temp_dir/manual"
"$temp_dir/manual"
swiftc -swift-version 5 -O -warnings-as-errors installer/InstallerCleanup.swift installer/ReleaseFeed.swift tests/cleanup/main.swift -o "$temp_dir/cleanup"
"$temp_dir/cleanup"
