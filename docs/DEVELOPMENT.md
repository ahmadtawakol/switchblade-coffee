# Building and distributing Coffee

[Install Coffee Basic from GitHub](../README.md#install-from-github) with Switchblade’s built-in installer. The optional Coffee Installer app adds the helper, automatic updates or both. Only maintainers need build tools. This project targets Apple silicon and macOS 15 or later.

## Local build

Run these commands from the root of the Coffee repository.

Use Xcode or Apple’s Command Line Tools, Python 3.9+, Git, Node.js 20+, `wasm-ld` on PATH and Switchblade in Applications. The pinned Switchblade SDK builds the WebAssembly module. Its toolchain script downloads and verifies Blood 0.0.26.

```sh
export SWITCHBLADE_REPO="$(mktemp -d)/switchblade"
git clone --filter=blob:none https://github.com/anomalyco/switchblade.git "$SWITCHBLADE_REPO"
git -C "$SWITCHBLADE_REPO" checkout --detach 5c9960ff1a4a5554598df506c7092086f969e05c
bash "$SWITCHBLADE_REPO/scripts/install-toolchain.sh" macos-arm64
bash scripts/build.sh
bash scripts/test.sh
bash scripts/test-basic.sh
bash scripts/build-installer.sh preview
bash scripts/test-installer.sh
bash scripts/test-feed.sh
```

The preview is ad-hoc signed for local review. Do not distribute the preview or use it to judge Gatekeeper’s treatment of a downloaded release.

## Packages and tests

- **Plugins** — `basic/` holds the two-file public GitHub plugin. `plugin/` contains the advanced template paired by the installer. Both use schema 2 with the same slug. Node runs the compiled module against a CBOR host fixture. Never copy a live module back to this folder. It contains a private key.
- **Helper** — The Swift files in `helper/` handle sleep sessions, schedules, the menu bar and widget clicks. Engine tests create temporary power assertions. Battery, scheduling, icon and widget tests use temporary settings. The helper is embedded as a separate signed executable in the installer.
- **Native installer** — SwiftUI in `installer/` installs, updates and removes the paired files. It validates the staged plugin with Switchblade and restores the previous helper and files if an upgrade fails. The integration test extracts the ZIP, verifies signatures and runtime dependencies, and exercises the installer using a temporary home with the real helper. A test driver replaces launchctl. Runtime checks use an empty tool search path.
- **Source installation** — `python3 scripts/install.py check` compiles the helper locally and validates a temporary plugin. The older developer-only Python installer is intended for isolated source testing of the helper. Use the native installer for mode changes and update management. The Python installer tests use a disposable home and fake service responses.

## Command-line setup

Coffee Installer 1.6.1 and later can add optional components to a fresh GitHub installation. From the extracted release directory, run `"./Coffee Installer.app/Contents/MacOS/CoffeeInstaller" --help` to see the syntax. A terminal assistant can use the same command as a person. For example, to install the helper and leave automatic updates off, run

```sh
"./Coffee Installer.app/Contents/MacOS/CoffeeInstaller" --setup --helper on --updates off
```

Both arguments are required, in that order. Use `on` or `off` for each. If both are off, skip the installer. The command requires a signed, notarized release, the default Switchblade profile and a normal user session. It checks the two Basic files against the bundled version and refuses to replace an existing setup. Open the installer window for changes or repairs.

On success the command exits with zero and reports both choices after checking the installed files and login items. On failure it exits with a nonzero status and writes the error to standard error. The preview build can exercise the parser and the isolated installer tests. It cannot apply options through the signed setup command.

The interactive installer offers to move its running copy to the Trash on exit after a successful install or update. The option defaults to on only when launched directly as `~/Downloads/Coffee Installer.app`. The user can uncheck it. ZIP files and other locations are excluded. Command-line callers manage their own temporary extraction.

## Update checks

Starting with 1.8.0, automatic updates use one of two paths. With the helper enabled, `CoffeeHelper` checks at startup and hourly within its existing process. With Basic alone, the per-user `local.switchblade.coffee.basic-updates` job runs `CoffeeUpdater --basic-updates` and exits. This is the same signed native binary in update-only mode. It skips pairing and the sleep service.

`~/Library/Application Support/SwitchbladeCoffeeUpdates/` contains the `owner` marker, the `last-check` timestamp and, for Basic only, `CoffeeUpdater`. A successful check starts the 24-hour interval. Failed checks and busy sessions can retry hourly. Migration retires the legacy `local.switchblade.coffee.updates` job and its saved `Coffee Installer.app`. The new paths stage a verified installer only for an actual update and remove it afterward.

Manual checks bypass the daily interval. Basic can fetch public release metadata over HTTPS and open a pinned installer download. The paired plugin asks the local helper to check, then separately requests installation of the exact offered version. Refreshes read local state only. The helper uses Launch Services to start the verified installer independently of the helper process it replaces.

`installer/ReleaseFeed.swift` checks a stable tag, a higher version and build, the expected download URL, a bounded ZIP, both Developer ID signatures, the signing team and a notarized Gatekeeper assessment. The installer rechecks the pairing and update settings under the setup lock. The helper grants a short idle reservation during replacement. Installation validates the paired files and checks the new helper version. Failed upgrades restore the preceding files and updater.

Tests use local releases and mock launchd registration. They exercise all four configuration choices, an active-session deferral, signed-release policy checks, simulated upgrades and rollback. Use a clean Mac account for a production Gatekeeper and login check.

## Prepare a public release

1. Set the same release version in both plugin manifests, the installer, the helper and the tests. Increment CFBundleVersion and match it in `helper/ManualUpdates.swift`. Check the GitHub owner, repository, tag and asset name. Start with a clean checkout and run all local build and test steps.
2. Set `COFFEE_SIGN_IDENTITY` to the full Developer ID Application identity. Run `bash scripts/build-installer.sh release`. The script signs the nested helper first, then signs the outer app with the hardened runtime and secure timestamps. It does not upload anything.
3. Verify the signed ZIP with `bash scripts/test-installer.sh dist/release/Coffee-Installer-for-notarization.zip`. With the publisher’s approval, submit that archive to Apple using `asc notarization submit --file dist/release/Coffee-Installer-for-notarization.zip --wait` or Apple’s notarytool. Review the result before continuing.
4. After Apple accepts the submission, run `bash scripts/finalize-release.sh`. This contacts Apple to staple the ticket, verifies Gatekeeper assessment, repacks the ticketed app and generates checksums. Test a quarantined download in a clean Mac account with actual login-item registration, upgrade and removal.
5. For the matching GitHub release, attach `Coffee-Installer-macOS.zip`, `switchblade.toml`, `plugin.wasm` and `SHA256SUMS` from `dist/public/`. The ZIP name must stay fixed for the README’s latest-release link. The two public plugin assets must come from Basic inside the verified app. Keep the paired plugin and login helper out of raw release assets.

See [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [GitHub release links](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases).
