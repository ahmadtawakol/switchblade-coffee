# Coffee for Switchblade

Coffee is a [Switchblade](https://github.com/anomalyco/switchblade) plugin that keeps your Mac awake for a download, a presentation, or as long as an app is running.

![Coffee widget illustration. An outlined mug means off. A filled mug shows an active timer.](docs/widget.svg)

**Click the mug** to turn Coffee on or off. **Click the text** to open timers, schedules and settings. Type **Coffee** in Switchblade to open the same controls.

## Install

**[Download Coffee Installer for Mac](https://github.com/ahmadtawakol/switchblade-coffee/releases/latest/download/Coffee-Installer-macOS.zip)** · [All releases](https://github.com/ahmadtawakol/switchblade-coffee/releases)

Requires an Apple silicon Mac running macOS 15 or later and Switchblade in Applications. Coffee was tested with Switchblade 0.1.4. You can install it without Xcode, Apple’s Command Line Tools, Python, Homebrew or Terminal.

1. Unzip **Coffee-Installer-macOS.zip** and double-click **Coffee Installer**.
2. Click **Install Coffee**. The app installs the plugin and a per-user login helper.
3. Open Switchblade and search for **Coffee**. Clear the search to see the mug.

If all three widget slots are occupied, disable an unused card in Switchblade’s **Widgets** settings. Keep Coffee Installer or download it again to update or remove Coffee.

### Why a helper?

The plugin draws the controls and widget. The included helper starts macOS’s `caffeinate` tool and manages timers, schedules, app-based sessions and battery limits even when the launcher is closed. The installer connects the two automatically for your account.

### Optional Switchblade download shortcut

If you prefer the Switchblade CLI, you can install the **Download Coffee Installer** shortcut from GitHub.

```sh
/Applications/Switchblade.app/Contents/MacOS/switchblade ext install github:ahmadtawakol/switchblade-coffee
```

Run **Download Coffee Installer** from Switchblade, then open the downloaded installer and click **Install Coffee**. The CLI adds only a download shortcut. Switchblade’s GitHub installer cannot register a native helper. The shortcut is independent of Coffee and can be removed with `/Applications/Switchblade.app/Contents/MacOS/switchblade ext remove coffee-setup`.

## Choose when your Mac can sleep

| In Switchblade | What it does |
| --- | --- |
| **Caffeinate** | Keeps your Mac awake until you stop the session. |
| **Decaffeinate** | Stops Coffee and turns off Switchblade’s own Keep Awake setting if active. Other apps’ sleep requests are left alone. |
| **Toggle Caffeinate** | Switches the combined state on or off. |
| **Caffeinate For…** | Takes a duration such as `45s`, `30m`, or `1h 30m`. A bare number means minutes. |
| **Caffeinate Until…** | Takes a time such as `5pm` or `17:30`, or a future local date and time in `YYYY-MM-DD HH:mm` format. |
| **Caffeinate While…** | Keeps your Mac awake until the selected running app quits. |
| **Schedule Caffeination** | Sets one interval per day. Enter `Mon,Wed,Fri`, `weekdays`, `weekends`, or `daily`, then use 24-hour start and end times. |
| **Show Sleep Blockers** | Lists the processes that are keeping your Mac or display awake. |
| **Coffee Settings** | Controls display and disk sleep, the menu-bar mug, battery cutoff and optional start when power is connected. |

The default session keeps the Mac, display and disk awake. For a long download, choose **Coffee Settings → Mac only** to let the screen turn off. The menu-bar mug, battery cutoff and power automation start disabled.

A manual session takes precedence over a schedule. Stopping during a scheduled interval skips that interval for today. A schedule won’t wake a sleeping Mac. Coffee doesn't change the system’s sleep timers.

## Update or remove

Open the latest **Coffee Installer**. Choose **Update Coffee** after ending an active Coffee session, or choose **Remove…** and confirm. Removal stops the helper, removes the login item and plugin, and preserves saved schedules and power preferences. Removing only the plugin folder leaves the helper running.

## How it works

The plugin talks to a local Swift helper over an authenticated connection to `127.0.0.1`. The helper uses macOS’s `caffeinate` tool so a timer can continue after you close Switchblade. **Coffee · External** means another process is running `caffeinate`. Coffee does not stop it.

Switchblade currently sends one activation for the whole widget. On activation, Coffee compares the pointer with the mug’s position. It does not install an input monitor or store pointer coordinates. Keyboard activation normally opens the controls. The mug can take about a second to change. See [local data, permissions and compatibility](PRIVACY.md) for the details.

## Troubleshooting

- **Coffee Offline** — Check **System Settings → General → Login Items & Extensions**. Reopen Coffee Installer if you need to update or remove Coffee.
- **Unknown icon warning** — Switchblade 0.1.4 may warn about `mug` and `mug.fill`. Both are native macOS symbols.
- **No widget** — Try searching for **Coffee**, make sure Coffee is enabled in Switchblade’s Extensions settings, and check the three-slot limit.
- **The mug opens controls** — Use **Toggle Caffeinate** directly. If reporting this, include macOS and Switchblade versions and your launcher size. Please keep local keys and installed files private.

## Development and credits

[Build, test and package Coffee](DEVELOPMENT.md). This independent community project is inspired by [Coffee for Raycast](https://www.raycast.com/mooxl/coffee). It uses the Switchblade plugin SDK and has no Raycast runtime dependency.

Coffee is available under the [MIT license](LICENSE). See [third-party notices](THIRD_PARTY.md).
