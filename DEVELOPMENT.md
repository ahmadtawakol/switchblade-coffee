# Building and distributing Coffee

The [user installation](README.md#install) is a double-click Mac app. Only maintainers need build tools. This project targets Apple silicon and macOS 15 or later.

## Local build

Use Xcode or Apple’s Command Line Tools, Python 3.9+, Git, Node.js 20+, `wasm-ld` on PATH and Switchblade in Applications. The pinned Switchblade SDK builds the WebAssembly module. Its toolchain script downloads and verifies Blood 0.0.26.

```sh
export SWITCHBLADE_REPO="$(mktemp -d)/switchblade"
git clone --filter=blob:none https://github.com/anomalyco/switchblade.git "$SWITCHBLADE_REPO"
git -C "$SWITCHBLADE_REPO" checkout --detach 5c9960ff1a4a5554598df506c7092086f969e05c
bash "$SWITCHBLADE_REPO/scripts/install-toolchain.sh" macos-arm64
bash build.sh
bash test.sh
bash scripts/build-installer.sh preview
bash scripts/test-installer.sh
```

The preview is ad-hoc signed for local review. Do not distribute the preview or use it to judge Gatekeeper’s treatment of a downloaded release.

## Packages and tests

- **Plugin** — The schema 2 manifest, WebAssembly source and controls live in `plugin/`. Node runs the compiled module against a CBOR host fixture. Never copy a live module back to this folder. It contains a private key.
- **Helper** — Swift engine tests create temporary power assertions. Battery, scheduling, icon and widget tests use temporary settings. The helper is embedded as a separate signed executable in the installer.
- **Native installer** — SwiftUI in `Installer/` installs, updates and removes the paired files. It validates the staged plugin with Switchblade and restores the previous helper and files if an upgrade fails. The integration test extracts the ZIP, verifies signatures and runtime dependencies, and exercises the installer using a temporary home with the real helper. A test driver replaces launchctl. Runtime checks use an empty tool search path.
- **Source installation** — `python3 install.py check` compiles the helper locally and validates a temporary plugin. The developer-only verbs `install`, `status` and `remove` are still available after building the module. The Python installer tests use a disposable home and fake service responses.
- **Download shortcut** — `setup/switchblade.toml` is a separate URL-only schema 1 extension. Its only command opens the release ZIP for the corresponding tag. The slug `coffee-setup` prevents a shortcut install from overwriting an existing `coffee` plugin.

## Prepare a public release

1. Set the same version in the plugin, native installer, helper, source installer, tests and setup shortcut. Check the GitHub owner, repository, tag and asset name. Start with a clean checkout and run all local build and test steps.
2. Set `COFFEE_SIGN_IDENTITY` to the full Developer ID Application identity. Run `bash scripts/build-installer.sh release`. The script signs the nested helper first, then signs the outer app with the hardened runtime and secure timestamps. It does not upload anything.
3. Verify the signed ZIP with `bash scripts/test-installer.sh dist/release/Coffee-Installer-for-notarization.zip`. With the publisher’s approval, submit that archive to Apple using `asc notarization submit --file dist/release/Coffee-Installer-for-notarization.zip --wait` or Apple’s notarytool. Review the result before continuing.
4. After Apple accepts the submission, run `bash scripts/finalize-release.sh`. This contacts Apple to staple the ticket, verifies Gatekeeper assessment, repacks the ticketed app and generates checksums. Test a quarantined download in a clean Mac account with actual login-item registration, upgrade and removal.
5. For the matching GitHub release, attach only `dist/public/Coffee-Installer-macOS.zip`, `dist/public/switchblade.toml` and `dist/public/SHA256SUMS`. The ZIP name must stay fixed for the README’s latest-release link. The public manifest must be the download shortcut. Keep the paired plugin and login helper out of raw release assets.

See [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) and [GitHub release links](https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases).
