[![Coffee for Switchblade. Keep your Mac awake. The Coffee controls show 30 minutes left in an active session.](docs/og.png)](#install-from-github)

# Coffee for Switchblade

Coffee is a [Switchblade](https://github.com/anomalyco/switchblade) plugin that keeps your Mac awake. Start with a simple toggle. Add the optional helper for timers, schedules and a live mug in the launcher.

## Install from GitHub

You’ll need an Apple silicon Mac running macOS 15 or later with Switchblade in Applications. Choose **one** method below. Neither requires Xcode, Apple’s Command Line Tools, Python or Homebrew.

### Install with AI

For a fresh install, paste this prompt into an AI assistant that can run commands on your Mac. Coffee Basic can save its settings, open Switchblade and HTTPS links, and contact `api.github.com` when you check for updates. After you approve those permissions, the assistant will ask about Coffee Helper and Automatic Updates separately and install only what you choose. You may need to approve a macOS prompt.

```text
Install Coffee Basic on my Mac using the Switchblade CLI at
/Applications/Switchblade.app/Contents/MacOS/switchblade

1. Use the default profile. Check for Coffee with `ext list --json`.
   Stop and tell me if Switchblade is missing, the check fails, a custom
   profile is in use, Coffee is listed, or this path already exists.
   ~/.config/switchblade/extensions/coffee
2. Run `ext install github:ahmadtawakol/switchblade-coffee` without --yes.
   Explain the requested permissions, including api.github.com for manual
   update checks, and wait for my approval. If the terminal requires --yes,
   rerun with that flag only after I approve.
3. Run `ext list --json` again. Verify that Coffee and Toggle Caffeinate
   are listed before continuing.
4. Ask me both questions and wait for my answers.
   - Do you want to install Coffee Helper? It starts at login and adds
     a live mug widget, timers, schedules and app-based sessions.
   - Do you want to enable Automatic Updates? Coffee will check GitHub
     daily and install verified updates when idle, even without the helper.
5. If I decline both, keep Basic and skip to step 7. Otherwise, download
   and unzip the official installer in a private temporary folder.
   https://github.com/ahmadtawakol/switchblade-coffee/releases/latest/download/Coffee-Installer-macOS.zip
   Verify the app with `codesign --verify --deep --strict` and
   `spctl --assess --type execute --verbose=2`. Require Notarized
   Developer ID and a version matching Basic (1.6.1 or later).
   Stop if any check fails.
6. Apply my choices for me. In the extracted folder run this command,
   replacing H and U independently with on for yes or off for no.
   "./Coffee Installer.app/Contents/MacOS/CoffeeInstaller" --setup --helper H --updates U
   Wait for a successful exit and check both reported settings against
   my answers. If setup fails, stop and tell me the error.
   After success, remove only the temporary folder you created for
   this download and extraction. Leave my existing downloads untouched.
7. Verify Coffee with `ext list --json`, report which options are enabled
   and tell me how to open Coffee. Leave Keep Awake unchanged.

Never use sudo or bypass macOS security. Leave system approvals to me.
```

### Install in Terminal

Run this command once, then review Switchblade’s permission prompt.

```sh
/Applications/Switchblade.app/Contents/MacOS/switchblade ext install github:ahmadtawakol/switchblade-coffee
```

### First run

Open **Coffee** in Switchblade. Choose **Toggle Caffeinate** to use the built-in Keep Awake command immediately. **Continue Without Helper** dismisses the offer. You can change your mind in **Coffee Settings**.

| | Basic | With Coffee Helper |
| --- | --- | --- |
| Toggle Keep Awake | Yes | Yes |
| Root card | Install helper to enable widget | Live state, timer and mug button |
| Timers, app sessions and weekly schedules | Hidden | Available |
| Sleep blockers, menu bar and battery settings | Hidden | Available |
| Check for Updates | Download the installer | Install directly in Settings |
| Automatic updates | Optional | Optional |

## Optional setup

Select **Install Optional Helper…** in Coffee or select the **Install helper to enable widget** card. This shows the setup details. Choose **Download Installer** to get the [prebuilt installer](https://github.com/ahmadtawakol/switchblade-coffee/releases/latest/download/Coffee-Installer-macOS.zip). Unzip it, open **Coffee Installer** and choose either, both or neither option.

- **Coffee Helper** adds the live widget and advanced commands. It starts at login and keeps timers running when Switchblade is closed.
- **Automatic Updates** checks GitHub daily and installs verified releases when idle. Coffee Helper handles this itself. With Basic alone, a small scheduled updater runs briefly and exits.

If you opened **Coffee Installer.app** directly from Downloads, the option to move it to the Trash after successful setup is on by default. Uncheck it to keep the app. The ZIP and copies in other folders stay untouched.

Confirm your choices, then reopen the launcher. With both switches off, no native background job is installed. If your assistant already applied your choices, you can skip this step.

## With Coffee Helper

![Coffee widget illustration. An outlined mug means off. A filled mug shows an active timer.](docs/widget.svg)

**Click the mug** to turn Coffee on or off. **Click the text** to open timers, schedules and settings. Type **Coffee** to open the same controls.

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
| **Coffee Settings** | Shows the installed version, checks for updates and controls power and menu bar preferences. |

The default session keeps the Mac, display and disk awake. For a long download, choose **Coffee Settings → Mac only** to let the screen turn off. The menu-bar mug, battery cutoff and power automation start disabled.

Under **Coffee Settings → Power**, the two cutoff settings work together.

- **Battery Cutoff** ends active Coffee sessions and blocks new ones below the percentage you choose. For example, a 20% cutoff allows sessions at 20% and stops them at 19%. Enter a number from 5 to 95 in steps of 5, or `off`.
- **Ignore Cutoff on AC** lets Coffee run below that percentage while your Mac is plugged in. Unplugging restores the cutoff. This option does nothing when Battery Cutoff is off. **Caffeinate When Plugged In** controls whether connecting power starts a session.

A manual session takes precedence over a schedule. Stopping during a scheduled interval skips that interval for today. A schedule won’t wake a sleeping Mac. Coffee doesn't change the system’s sleep timers.

## Update or remove

Open **Coffee Settings → Check for Updates** to see the installed version and check GitHub for a newer release. Checking never installs an update on its own.

- **With Coffee Helper**, choose **Update to** followed by the version number. Coffee verifies the download and updates the plugin and helper together. Your pairing, preferences and automatic update choice stay intact. If a Coffee session is running, end it before installing.
- **With Basic**, choose **Download Update…** and open Coffee Installer to finish. Switchblade’s plugin sandbox cannot replace its own files. You can also repeat the GitHub installation command for Basic.

**Automatic Updates** waits 24 hours after a successful check. If a session is active or a check fails, Coffee can retry the next hour. Manual checks work even when automatic updates are off.

Starting with 1.8.0, Coffee keeps no copy of the installer for updates. Upgrading removes the old saved installer and its scheduled job while preserving your update preference.

If you’re upgrading from a release before 1.7.0, [download Coffee Installer](https://github.com/ahmadtawakol/switchblade-coffee/releases/latest/download/Coffee-Installer-macOS.zip) and choose **Update Coffee**. Running the GitHub install command over a helper installation replaces the paired plugin with Basic.

To change either option, download Coffee Installer again from **Coffee Settings**. Switching off **Coffee Helper** restores Basic. Turning off **Automatic Updates** stops automatic checks and removes the Basic updater if present.

For a Basic-only install with no optional jobs, run `/Applications/Switchblade.app/Contents/MacOS/switchblade ext remove coffee`. If you have enabled either option, choose **Remove Coffee…** in Coffee Installer so the jobs are removed as well. Saved schedules and power preferences survive removal.

## Troubleshooting

- **No card** — Switchblade has three widget slots. Search for Coffee or free a slot in Widgets settings.
- **Install helper to enable widget** — This is the setup card. Select it for instructions. If the helper was previously installed, check **System Settings → General → Login Items & Extensions** or reopen Coffee Installer to repair it.
- **Unknown icon warning** — Switchblade 0.1.4 may warn about `mug` and `mug.fill`. Both are native macOS symbols.
- **Clicking the mug opens controls** — Use **Toggle Caffeinate** directly. With the helper installed, Coffee checks the pointer against the live card layout. Some virtual pointers do not move the system cursor.

Read [local data and permissions](docs/PRIVACY.md) before sharing bug reports. Never upload installed files or pairing keys.

## Development and credits

[Build, test and package Coffee](docs/DEVELOPMENT.md). This independent community project is inspired by [Coffee for Raycast](https://www.raycast.com/mooxl/coffee). It uses the Switchblade plugin SDK and has no Raycast runtime dependency.

Coffee is available under the [MIT license](LICENSE). See [third-party notices](docs/THIRD_PARTY.md).
