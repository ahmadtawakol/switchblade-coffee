# Coffee for Switchblade

Keep your Mac awake for a download, a presentation, or as long as an app is running. Coffee adds a mug to [Switchblade](https://github.com/anomalyco/switchblade) so you can see what’s active and stop it from the launcher.

![Coffee widget illustration. An outlined mug means off. A filled mug shows an active timer.](docs/widget.svg)

**Click the mug** to turn Coffee on or off. **Click the text** to open timers, schedules and settings. Type **Coffee** in Switchblade to open the same controls.

## Install

You’ll need an Apple silicon Mac running macOS 15 or later, Switchblade in Applications, Python 3.9 or later and [Apple’s Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools) or Xcode. Coffee was tested with Switchblade 0.1.4.

1. Open **Releases** on GitHub. Download **Coffee-1.5.1-macOS-arm64.zip** and unzip it. GitHub’s automatic source archives require an [additional build step](DEVELOPMENT.md).
2. In Terminal, type `cd` followed by a space, drag in the extracted folder, then press Return.
3. Run the installer as your normal user.

```sh
python3 install.py install
```

4. Open Switchblade and search for **Coffee**. Clear the search to see the mug. If the three widget slots are occupied, disable an unused card in Switchblade’s **Widgets** settings.

If you need Apple’s tools, run `xcode-select --install` and finish installation before step 3. You can preview the build and validation without installing with `python3 install.py check`.

The ZIP contains a prebuilt WebAssembly plugin and Swift source. The installer compiles the helper locally and sets up a per-user login item. Switchblade’s `ext install` command alone cannot install the helper or pair it with the plugin. Coffee requires no administrator password.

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

Run these commands from an extracted release folder.

| Task | Command |
| --- | --- |
| Check the running helper | `python3 install.py status` |
| Update after ending your active Coffee session | `python3 install.py install` |
| Stop the helper and remove the extension and login item | `python3 install.py remove` |

Removal preserves saved schedules and power preferences. Deleting only the plugin folder leaves the helper running.

## How it works

The plugin talks to a local Swift helper over an authenticated connection to `127.0.0.1`. The helper uses macOS’s `caffeinate` tool so a timer can continue after you close Switchblade. **Coffee · External** means another process is running `caffeinate`. Coffee does not stop it.

Switchblade currently sends one activation for the whole widget. On activation, Coffee compares the pointer with the mug’s position. It does not install an input monitor or store pointer coordinates. Keyboard activation normally opens the controls. The mug can take about a second to change. See [local data, permissions and compatibility](PRIVACY.md) for the details.

## Troubleshooting

- **Coffee Offline** — Run the status command above and check **System Settings → General → Login Items & Extensions**. If necessary, reinstall from a clean release.
- **Unknown icon warning** — Switchblade 0.1.4 may warn about `mug` and `mug.fill`. Both are native macOS symbols. Look for the successful validation message.
- **No widget** — Try searching for **Coffee**, make sure Coffee is enabled in Switchblade’s Extensions settings, and check the three-slot limit.
- **The mug opens controls** — Use **Toggle Caffeinate** directly. If reporting this, include macOS and Switchblade versions and your launcher size. Please keep local keys and installed files private.

## Development and credits

[Build, test and package Coffee](DEVELOPMENT.md). This independent community project is inspired by [Coffee for Raycast](https://www.raycast.com/mooxl/coffee). It uses the Switchblade plugin SDK and has no Raycast runtime dependency.

Coffee is available under the [MIT license](LICENSE). See [third-party notices](THIRD_PARTY.md).
