# Mac Modes for T3 Code

Mac Modes is a macOS menu bar app that lets you tell T3 Code agents when your Mac is available for work.

## Why I built this

I run my coding agents on a Linux server. When I started shipping iOS apps, I could only afford one Mac. It was also the laptop I took with me.

Every time I left home, I needed my agents to pause work that depended on the Mac while continuing everything else on Linux. When I came back, I wanted to resume that work with one click.

That's why I built Mac Modes.

[Download Mac Modes 1.2.0 for Apple Silicon](https://github.com/LetterXbox/mac-modes-for-t3-code/releases/download/v1.2.0/MacModes-1.2.0-arm64.zip) · macOS 15 or later

## Default modes

Fresh installs use two built-in default modes that match [modes.json](modes.json):

| Mode | AC power | Tailscale | T3 threads |
|---|---|---|---|
| **Home** | Required | On | Resume |
| **On the Go** | Any | Off | Pause |

Fresh defaults use Tailscale alone. Unless a profile sets `systemProxy` or `enhancedMode` to `on` or `off`, Mac Modes does not show, probe, or control ClashMac.

Start from [examples/clashmac.json](examples/clashmac.json) to opt into ClashMac System Proxy and Enhanced Mode (**Home**, **Stable Place**, and **On the Go**). See [examples/modes.json](examples/modes.json), [examples/switches](examples/switches), and the [external switches guide](docs/switches.md) to control other apps, commands, menus, or Shortcuts.

## Menu bar and manager window

Click the menu bar icon (`switch.2` when unset, the active mode symbol when active, `arrow.trianglehead.2.clockwise` while switching or sending, or an orange warning triangle when state drifts) to open these controls:

- **Mode header and mode items.** Show the active mode summary, **Set Up Menu Access…** when a configured mode needs Accessibility access, configured modes with notification badges such as `Resume 1` or `Pause 1`, and **Clear Mode** when a mode is active.
- **Switches** submenu. Lists up to 15 switches with items needing attention first, followed by **Manage Switches…** (with a count badge when more than 15 exist) and **Refresh Status** (`⌘R`).
- **Manage Switches…** (`⌘,`). Opens the **Mac Modes** manager window on the **Switches** tab.
- **Threads** submenu. Lists saved threads with checkboxes and status badges (`New`, `Paused`, `Resumed`, `Leaving`, or `Check T3`), followed by **Manage Threads & Settings…**. Newly saved threads can receive Resume or Pause on first use without a prior Pause. When an active mode has pending notifications, **Send Pause (N)** or **Send Resume (N)** appears below **Threads**.
- **Prepare to Leave** and **Cancel Departure**. Send or withdraw advance departure notices for checked threads.
- **Check for Updates…** Checks the GitHub release feed for signed updates when no switch, send, or thread lookup is in progress.
- **Quit Mac Modes** (`⌘Q`). Exits the app when no switch, send, or thread lookup is in progress.

The **Mac Modes** manager window has four tabs:

- **Switches.** Provides a mode picker (**Choose Mode** and **Clear Mode**), a status summary, a **Refresh status** button, and a search field that filters switches by name or `id`. Unapproved external switches show **Review…**, and approved switches provide **Revoke Approval** in their **…** menu.
- **Order.** Lists each mode's configured actions (Tailscale, external switches, T3 notifications, and ClashMac) in run order. Drag rows or click the up and down buttons to reorder actions, click **Reset** to restore the default order, and save changes directly to `modes.json`. Shows a warning when T3 notifications run while Tailscale would be off.
- **Threads.** Adds T3 thread links, toggles thread selection, shows delivery badges and row errors, resets sent state, removes threads, and runs **Send Pause (N)** or **Send Resume (N)**.
- **Settings.** Configures **T3 Server (SSH)** settings, **Launch at Login**, and **Updates** (manual update checks, optional daily checks, and automatic download and install).

## Configure modes and external switches

Edit [modes.json](modes.json) or another profile file, then validate offline or push it to a Mac over SSH with `scripts/push-modes.py`. Replace `my-mac` with your own SSH config alias:

```bash
scripts/push-modes.py --check
scripts/push-modes.py --check examples/clashmac.json
scripts/push-modes.py my-mac modes.json
```

`--check` validates the named file (or `modes.json` when omitted) and every JSON file in the `switches` folder beside it without connecting. Pushing requires both the SSH alias and the modes file path, because the named file replaces `modes.json` on the Mac.

`scripts/push-modes.py` writes `modes.json` and every switch referenced by its profiles into `~/Library/Application Support/MacModes/` with `0600` permissions, replaces files atomically (`modes.json` last), and verifies the written bytes on the Mac. It connects with `BatchMode=yes`, `StrictHostKeyChecking=yes`, `ClearAllForwardings=yes`, and `ForwardAgent=no`, and leaves `state.json` and `switch-trust.json` untouched.

Mac Modes reloads `modes.json` when the menu or manager window opens, on **Refresh Status**, and before every switch or send. Clicking an outdated menu or window changes nothing. If the active mode is removed or its behavior changes, Mac Modes clears it and asks you to choose again. Delete `~/Library/Application Support/MacModes/modes.json` on the Mac to restore the built-in defaults. If `modes.json` is invalid, Mac Modes shows a warning, keeps the last valid modes for the session (blocking external switches), and blocks switching when no valid file is loaded.

Each object in `profiles` (1 to 12 profiles) uses these keys, and any unknown key is rejected:

| Key | Required | Values |
|---|---|---|
| `id` | Yes | Unique stable identifier (1 to 64 letters, digits, `_`, or `-`). Keep it when renaming a mode. |
| `name` | Yes | Unique display name (1 to 40 visible characters), also substituted for `{mode}` in T3 messages. |
| `symbol` | Yes | SF Symbol name. Missing symbols fall back to `switch.2`. |
| `tailscale` | Yes | `on`, `off`, or `manual` (leave alone). |
| `requiresAC` | Yes | `true` or `false`. |
| `notify` | Yes | `pause`, `resume`, or `none`. |
| `systemProxy` | No | `on`, `off`, or `manual` (defaults to `manual`). |
| `enhancedMode` | No | `on`, `off`, or `manual` (defaults to `manual`). |
| `switches` | No | Ordered list of up to 12 `{ "id", "state" }` entries (`on`, `off`, or `manual`). See [docs/switches.md](docs/switches.md). |
| `order` | No | Ordered list of every configured action for this mode using `"tailscale"`, `"clashMac"`, `"notify"`, and `"switch:<id>"`. When omitted, ClashMac runs last. |

Every `modes.json` file must also follow these validation rules:

- `notify: "resume"` requires `requiresAC: true` and `tailscale` set to `on` or `manual`. AC power and Tailscale are checked again before each Resume send.
- `systemProxy: "on"` requires `enhancedMode: "off"`, and `enhancedMode: "on"` requires `systemProxy: "off"`.
- The optional top-level `departureMinutes` array sets 1 to 10 unique whole-minute presets from 1 to 1440 (default `[30, 60, 120, 180]`).

## How a switch runs

Before changing anything, Mac Modes checks prerequisites:

- **Accessibility first.** If a mode controls ClashMac or sets a `menu` external switch to `on` or `off`, Mac Modes checks Accessibility access before changing anything, including activating the mode, sending Pause, or disconnecting Tailscale. Modes that do not need Accessibility access still run.
- **Switch approval.** Before changing anything, Mac Modes prompts you to review any unapproved external switch that the mode sets to `on` or `off`. Choosing **Cancel** changes nothing and sends nothing. For `resume` and `none` modes, a missing or invalid switch definition also stops the run before any change.

Actions then run in each mode's configured `order`, which you can edit in the **Order** tab of the manager window or in `modes.json`. When `order` is omitted, Mac Modes runs ClashMac last:

- **Resume modes.** Check AC power, connect Tailscale (`on`), run external switches, activate the mode and send Resume, then apply ClashMac steps if configured. Any failure before activation stops the switch before Resume runs.
- **Pause modes.** Check requirements, activate the mode, send Pause while the connection is still up, run external switches, disconnect Tailscale (`off`), then apply ClashMac steps if configured. A failed external switch stops any remaining external switches while built-in Pause steps continue.
- **`none` modes.** Check requirements, connect Tailscale (`on`), run external switches, disconnect Tailscale (`off`), apply ClashMac steps if configured, then activate the mode.

You can reorder any action per mode and interleave external switches with built-in steps. If T3 notifications run while Tailscale would be off (Pause after Tailscale disconnects, or Resume or Pause before Tailscale connects), both the **Order** tab and `scripts/push-modes.py` show a warning. Selecting the mode again repeats the switch.

When a profile configures ClashMac, Mac Modes controls ClashMac through macOS Accessibility without reading controller API secrets. It turns one ClashMac control off before turning the other on, confirms each state change before continuing, and toggles System Proxy only when ClashMac's saved and running states match and any active proxy points at ClashMac's local ports. Proxies from other apps, PAC files, and auto-discovery are never touched.

External switches and their status checks never run at launch, on menu open, on refresh, or in the background. **Send Resume** rechecks required external switches before sending to the first thread.

## Approval and risks of external actions

External switches (`app`, `command`, `menu`, and `shortcut`) live in `switches/<id>.json` beside `modes.json`. See [docs/switches.md](docs/switches.md) for schemas, status labels, and examples.

Before a switch runs for the first time, or after any byte changes in its JSON file, Mac Modes opens an approval prompt showing every literal action, the timeout, and the file's SHA-256 digest. Only the app writes `~/Library/Application Support/MacModes/switch-trust.json` (`0600`). You can review switches in advance from **Manage Switches…** (**Review…**) and revoke any approval from the switch's **…** menu (**Revoke Approval**).

Mac Modes validates switch files and bounds command execution:

- It rejects unknown JSON keys, files larger than 64 KB, symlinks, relative executable paths, shells (`sh`, `bash`, `zsh`, and similar launchers), `env`, `xargs`, `osascript`, `sudo`, `su`, `doas`, credential-like flags, and targets naming Tailscale, ClashMac, or Mac Modes.
- It rejects executables that are not regular files, are world-writable, have setuid or setgid bits, or are owned by someone other than you or root.
- It runs commands directly via `posix_spawn` with a minimal environment (`PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG`), `/dev/null` for stdin and stderr, a 64 KB stdout limit, and a 1 to 60 second timeout (10 seconds by default).

Understand these risks before approving an external switch:

- External actions run as your macOS user account and can change your Mac, files, and apps.
- Approval pins only the switch JSON file's SHA-256 digest, not later updates to the app, executable, or macOS Shortcut that it runs.
- macOS may treat child commands launched by Mac Modes as Mac Modes when checking privacy permissions, including Accessibility.
- `switch-trust.json` is readable and writable by other software running as your user. It guards against unreviewed pushed definitions, not against malware already running in your account.
- A timed-out command receives `SIGTERM` and then `SIGKILL` on its process group, which stops child processes unless they move to another process group. A macOS Shortcut can keep running after `/usr/bin/shortcuts` exits.
- Never store passwords, tokens, or API keys in switch files.

## Prepare to leave

While your Mac is still online, check the threads you want to notify in **Threads**, open **Prepare to Leave**, and choose a preset such as **In 30 minutes** or **In 1 hour**. Mac Modes sends each eligible thread the same ISO 8601 deadline and asks it to checkpoint work on the sending Mac and show an acknowledgement prompt titled `Mac work is safe to pause`.

The `Leaving` badge confirms delivery only. Check each thread for readiness or blockers and clear pending prompts before sending again, because Mac Modes skips threads waiting for input.

Choose **Cancel Departure** to withdraw the notice for checked threads with a delivered deadline. Cancellation does not send Resume. Choose a `pause` mode such as **On the Go** yourself to send Pause and disconnect Tailscale; a successful Pause clears the saved deadline. Unplugging, sleeping, and reaching the deadline never switch modes, and there is no background timer.

## Install and build

Mac Modes requires macOS 15 or later on Apple Silicon (`arm64`).

### Install from a release archive

Download the signed and notarized [release archive](https://github.com/LetterXbox/mac-modes-for-t3-code/releases/download/v1.2.0/MacModes-1.2.0-arm64.zip), unpack it, and move `MacModes.app` into `/Applications`.

The built-in default modes need no Accessibility access. If a configured mode controls ClashMac or sets a `menu` external switch to `on` or `off`, Mac Modes opens the manager window at launch when Accessibility access is missing and names the controls that need access. Click **Open System Settings**. Under **Privacy & Security**, look for **System & App Protection Override** on macOS 27.3 or later, or **Accessibility** on earlier versions. If **MacModes.app** is missing, drag its icon from the manager into the list or click **+** and choose it from Applications. Review the requested access and approve it in macOS. Return to Mac Modes to clear the warning and choose your mode. You can close the manager window and use modes that do not need Accessibility access, or reopen setup from **Set Up Menu Access…** in the menu bar.

### Update Mac Modes

Release builds use Sparkle 2.11.2 to verify and install signed updates from the GitHub release feed. To check for an update manually, choose **Check for Updates…** from the menu bar or from the **Updates** section of **Settings**.

Background update checks are off by default. In the **Updates** section of **Settings**, turn on **Check daily for updates** to check once a day. Once daily checks are on, you can also turn on **Download and install updates automatically**. Turning off **Check daily for updates** turns off both options.

If you are upgrading from 1.0.0 or 1.0.1, quit Mac Modes and replace `/Applications/MacModes.app` manually once. If you are on 1.1.0 or later, choose **Check for Updates…** to update from inside the app.

### Build from source on a Mac

Run the unit tests and package the app bundle on an Apple Silicon Mac with Swift 6:

```bash
swift test
python3 -m unittest discover -s Tests/scripts
./scripts/package-app.sh 1.2.0 11
```

During the build, SwiftPM downloads the pinned Sparkle 2.11.2 binary archive and verifies it against the checksum in `Package.swift`. `scripts/package-app.sh` writes `outputs/MacModes.app` and signs it with a locally installed `Developer ID Application` certificate by default so macOS keeps Accessibility permissions across rebuilds. Pass `--ad-hoc` for local unsigned testing.

## Set up T3 Code notifications safely

T3 Code integration is optional. If you leave **SSH Target** empty, you can switch local modes and external switches without connecting to a T3 host.

1. Move `MacModes.app` into `/Applications` and open it.
2. Confirm that non-interactive SSH works from your Mac to your T3 host using key authentication and an existing `known_hosts` entry. Mac Modes runs `/usr/bin/ssh` with `BatchMode=yes`, `StrictHostKeyChecking=yes`, `ClearAllForwardings=yes`, `ForwardAgent=no`, and `ForwardX11=no`.
3. Click the menu bar icon (`switch.2`), open **Threads**, choose **Manage Threads & Settings…**, and switch to **Settings**.
4. Under **T3 Server (SSH)**, enter **SSH Target**, optional **SSH HostName**, **Remote t3 Path** (defaults to `t3`), and **Environment ID** (recommended so Mac Modes accepts links and sends only for that T3 environment). Review **Pause Message ({mode})** and **Resume Message ({mode})**, then click **Save**.
5. Switch to **Threads**, paste a T3 thread link (`https://.../threads/<env>/<id>`, `t3-thread://v2/<env>/<id>`, or Markdown `[Name](<link>)`), and click **Add**. Test with a non-critical thread first.

Every T3 send runs through these safety guards:

- **Preflight check.** Before sending, Mac Modes runs `t3 thread show <threadID> --messages 0 --json`, verifies the returned thread ID and environment ID, and skips archived, active, or waiting threads. Before Resume, it also rechecks AC power, Tailscale, and any ClashMac steps ordered before sending. Manual **Send Resume** rechecks AC power, Tailscale, ClashMac (if configured), and all required external switches.
- **Pre-send lockout and receipt check.** Before calling `t3 thread send`, Mac Modes marks the thread `Check T3` (uncertain) and writes `~/Library/Application Support/MacModes/state.json` (`0600`). If the write fails, nothing is sent. If the delivery receipt is missing, invalid, or reports that T3 treated the message as an answer to a pending question, the thread stays locked at `Check T3` until you inspect T3 and click **Reset sent state**.

## Remove T3 configuration, switches, or the app

Use these steps to disable notifications, remove switches, or uninstall Mac Modes:

- **Stop notifying a thread.** Uncheck it in **Threads**, or remove it with the trash button (**Remove thread**) in the **Threads** tab.
- **Disable T3 notifications.** Remove all saved threads in **Threads**, or clear **SSH Target** in **Settings** and click **Save**.
- **Remove an external switch.** Delete it from every profile in `modes.json`, push or update `modes.json`, choose **Revoke Approval** from the switch's **…** menu in **Manage Switches…**, and delete `~/Library/Application Support/MacModes/switches/<id>.json`.
- **Uninstall Mac Modes.** Turn off **Launch at Login** in **Settings**, choose **Quit Mac Modes**, delete `/Applications/MacModes.app`, delete `~/Library/Application Support/MacModes`, and remove **Mac Modes** from **System Settings**, **Privacy & Security**, **System & App Protection Override** (formerly **Accessibility**) if granted.

## License

Mac Modes for T3 Code is released under the [MIT License](LICENSE). Bundled Sparkle 2.11.2 is distributed under the license in [docs/Sparkle-LICENSE.txt](docs/Sparkle-LICENSE.txt).
