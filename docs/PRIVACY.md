# Local data and permissions

## Coffee Basic

Basic runs inside Switchblade's WebAssembly sandbox. It can remember whether you dismissed the helper offer and open two kinds of links. The Keep Awake toggle uses a Switchblade command link. A download action opens the Coffee Installer ZIP on GitHub in your browser. The installation notice in the widget does not contact a server. Basic needs no local service, pairing key or network permission of its own.

The standard installer downloads `switchblade.toml` and `plugin.wasm` from GitHub Releases. As with other downloads, GitHub receives an ordinary request. With both optional switches off, Coffee installs no native background jobs.

The [AI installation prompt](https://github.com/ahmadtawakol/switchblade-coffee#install-with-ai) asks your assistant to run commands locally. If you opt into either feature, it downloads Coffee Installer and passes both choices to its setup command. The installer checks the signed app and applies the same choices as the installer window. Coffee does not send your files or pairing key to the assistant. Your assistant may see command output, including installed extension names.

## Optional Coffee Helper

The helper runs as your macOS user outside the plugin sandbox. A per-user login item keeps it available when the launcher is closed. An authenticated loopback connection on `127.0.0.1` connects it to the advanced plugin. The installer generates the key and chooses the port on your Mac.

- **Power and processes.** Coffee checks process names and IDs to count other `caffeinate` processes. It checks Switchblade’s Keep Awake assertion to show a combined status. When requested, the app picker lists running apps and Sleep Blockers reads power assertions, which can include activity descriptions.
- **Battery.** Battery and adapter checks run when the corresponding power features are enabled.
- **Widget clicks.** On a widget activation, the helper samples the pointer and elapsed input-event times and checks Switchblade’s window geometry and semantic UI tree. It does not monitor keystrokes, save pointer coordinates or take screenshots. The last route and an activation count stay in memory. Virtual cursors or future layout changes may affect click routing.
- **Launcher control.** The helper uses the installed Switchblade CLI to check state, open the controls and report errors. A stop request checks the built-in Keep Awake assertion before toggling it off. Timer expiry leaves a separate Keep Awake request alone.

Switchblade 0.1.4 uses the extension's icon as a fallback for mug symbols outside its per-widget catalog. On a state change, Coffee updates the icon and version suffix in its own manifest. With the launcher visible, Coffee creates and immediately unlinks a private empty temporary file in the existing `~/Applications` directory so Switchblade refreshes its cached icon. Without this folder, the icon can lag until the next summon. No application bundle is edited.

## Optional automatic updates

The updater is independent of Coffee Helper. Enabling it saves a copy of Coffee Installer, including its inactive bundled resources, and registers a separate scheduled job. In Basic mode it never registers or starts the sleep helper. Disabling automatic updates removes the job and its saved installer.

The job runs briefly at login and periodically to check eligibility. It checks GitHub for a stable release at most once every 24 hours and exits. It defers while a managed session is active. Requests go to the public repository’s GitHub API and release download hosts. They contain no Coffee preferences, app lists, local keys or usage history. The updater verifies the publisher and the release before using any downloaded code. See [update checks](DEVELOPMENT.md#update-checks).

## Files on your Mac

| Path | Purpose |
| --- | --- |
| `~/.config/switchblade/extensions/coffee/` | Basic or paired plugin files |
| `~/Library/Application Support/SwitchbladeCoffee/` | Optional helper, port, private key, preferences, schedules and diagnostic log |
| `~/Library/LaunchAgents/local.switchblade.coffee.plist` | Optional helper login item |
| `~/Library/Application Support/SwitchbladeCoffeeUpdates/` | Optional updater, last-check time and temporary private staging |
| `~/Library/LaunchAgents/local.switchblade.coffee.updates.plist` | Optional scheduled update job |
| `~/Library/Caches/local.switchblade.coffee/` | Setup lock |

**Do not share or sync an installed plugin.** An advanced installation embeds the local key in its WebAssembly file. Share the original public release files or source.

Open Coffee Installer and choose **Remove Coffee…** to stop both jobs and uninstall the plugin. Saved schedules and power preferences remain for a reinstall. Basic’s dismissal preference lives in Switchblade’s plugin store.
