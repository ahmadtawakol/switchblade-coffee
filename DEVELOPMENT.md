# Build and test Coffee

The release ZIP already has the unconfigured WebAssembly module. End users can [install from a release](README.md#install) without the Blood compiler or Node.js.

## Source checkout

Use macOS 15 or later on Apple silicon with Xcode Command Line Tools, Python 3.9+, Git, Node.js 20+ and a `wasm-ld` executable on your PATH. Install [Switchblade](https://github.com/anomalyco/switchblade) in Applications for its validator. If you use Homebrew, `brew install lld` provides the linker.

From the Coffee repository root, prepare the matching Switchblade SDK in a separate folder. The toolchain script downloads and verifies the pinned Blood compiler.

```sh
export SWITCHBLADE_REPO="$(mktemp -d)/switchblade"
git clone --filter=blob:none https://github.com/anomalyco/switchblade.git "$SWITCHBLADE_REPO"
git -C "$SWITCHBLADE_REPO" checkout --detach 5c9960ff1a4a5554598df506c7092086f969e05c
bash "$SWITCHBLADE_REPO/scripts/install-toolchain.sh" macos-arm64
bash build.sh
bash test.sh
```

`build.sh` compiles the plugin into `plugin/plugin.wasm`, validates a temporary paired copy and builds the native helper in a temporary directory. Run `python3 install.py install` separately to install it. The installer also compiles the helper locally. It requires the normal Switchblade profile and refuses to replace an active managed session.

## Tests

- **Installer** — isolated homes and fake service responses for fresh installs, upgrades, rollback, validation, permissions and removal. No real login items change.
- **WebAssembly** — Node loads the actual module and mocks Switchblade’s CBOR host. Tests exercise widget updates, activation, lists, settings and forms.
- **Swift** — tests create short-lived local sleep assertions with temporary settings. They verify expiry, schedules, external ownership, simulated battery transitions, mug symbols, and click geometry. They do not require toggling a running user’s Keep Awake setting.

## Release checklist

1. Start from a clean checkout. Confirm the version in the manifest matches the installer, mug updater, tests and documentation.
2. Build and test as above. Never copy a module from a live installation.
3. Run `python3 scripts/package.py`. It creates an allowlisted ZIP and matching SHA-256 file under `dist/`.
4. From `dist/`, run `shasum -a 256 -c Coffee-1.5.1-macOS-arm64.zip.sha256`. Unzip into a clean folder and run `python3 install.py check` there.
5. On a separate test account, verify fresh install, both mug states, controls, update and removal. Confirm the original power settings remain unchanged.
6. Use the versioned ZIP and checksum as the release assets. The standard Switchblade two-file install route cannot configure the helper. Do not attach a paired module or its key.
