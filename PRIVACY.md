# Local data and compatibility

## What runs

Coffee uses a sandboxed WebAssembly plugin and a native helper that runs as your macOS user. Coffee Installer includes the prebuilt helper and registers `local.switchblade.coffee` as a per-user LaunchAgent. The helper continues to run after you quit Switchblade. Logging out ends manual sessions. Weekly schedules persist.

The plugin and helper use a loopback-only HTTP connection. Installation creates a random local key and chooses a port. The helper requires that key on every request and accepts a fixed list of actions. Coffee has no analytics service or cloud account. The helper has the permissions of your macOS user and runs outside the WebAssembly sandbox.

The optional **Download Coffee Installer** shortcut opens a GitHub Releases download in your browser. GitHub receives an ordinary download request. You can skip this shortcut and download Coffee Installer directly. The installer does not fetch executable files during setup.

## What Coffee reads

- **Power and processes.** Status checks read process names and IDs to count other `caffeinate` processes and check Switchblade’s Keep Awake assertion. When requested, the app picker lists running apps and Sleep Blockers reads macOS power assertions. These can contain app names and activity descriptions.
- **Battery.** Battery and adapter checks run when the corresponding power features are enabled.
- **Widget activation.** Switchblade 0.1.4 exposes a single card action. Coffee checks the current pointer, button state, elapsed input-event times, launcher window geometry and the launcher’s semantic UI tree when the widget is activated. It uses these to distinguish the mug from the text. It does not read typed characters, install an event tap or take screenshots. The latest route and an activation count stay in memory until the helper exits. A delayed click, a virtual cursor or a future layout change can affect routing.
- **Launcher control.** The helper uses the installed Switchblade command line to check state, open Coffee’s controls and report errors. Decaffeinate checks the live Keep Awake assertion before issuing a single off toggle. An automatic timer expiry leaves a separate Keep Awake request alone.

## Files

| Path | Purpose |
| --- | --- |
| `~/.config/switchblade/extensions/coffee/` | Two paired plugin files and an ownership marker. |
| `~/Library/Application Support/SwitchbladeCoffee/` | Helper, pairing key, port, preferences, optional schedules, menu setting and diagnostic log. |
| `~/Library/LaunchAgents/local.switchblade.coffee.plist` | Starts the helper at login. |

**Keep the installed plugin and its key private.** The installed WebAssembly file contains the key. Exclude these paths from public dotfiles and sync. Share the original release ZIP or the source repository.

The root widget uses the extension’s icon as a fallback because Switchblade 0.1.4 has a limited per-widget icon catalog. On a state transition, Coffee updates the icon and version suffix in its own manifest. When the launcher is visible, Coffee creates and immediately unlinks a private, empty temporary file in the existing `~/Applications` directory. This prompts Switchblade’s app watcher to refresh the cached icon. No app bundle is edited. Without that folder, the symbol can lag until the next summon.

Choose **Remove…** in Coffee Installer to unload the agent and remove the paired files. The installer leaves saved schedules and power preferences in the Application Support folder. You can remove that folder after uninstalling if you no longer need the settings.
