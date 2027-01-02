# External switches

A switch tells Mac Modes how to check, turn on and turn off something outside its built-in controls. Tailscale is built in and needs no file. [ClashMac](#use-clashmac) is built in but off unless a mode asks for it. Each one is a JSON file in the `switches` folder beside `modes.json`. Adding one needs no rebuild.

```text
MacModes/
├── modes.json
├── switches/
│   ├── music.json
│   └── work-focus.json
└── switch-trust.json    written only by the app
```

List the switches a profile uses, in the order they should run:

```json
"switches": [
  { "id": "music", "state": "off" },
  { "id": "work-focus", "state": "on" }
]
```

`id` is the file name without `.json`: lowercase letters, digits and `-`. `state` is `on`, `off` or `manual` (leave alone). A profile can use up to 12.

To control the order of external switches relative to Tailscale, T3 notifications, and ClashMac, add an optional `order` list to the profile (or drag steps in the **Order** tab of the manager window, which saves directly to `modes.json`):

```json
"order": ["tailscale", "switch:music", "notify", "switch:work-focus", "clashMac"]
```

When `order` is present, it must list every configured (non-`manual` / non-`none`) action in that profile once using `"tailscale"`, `"clashMac"`, `"notify"`, and `"switch:<id>"`. When omitted, ClashMac runs last by default.

## Add a switch

1. Write `switches/<id>.json`, starting from one of the [examples](../examples/switches).
2. Add it to a profile in `modes.json`.
3. Check your file, then push it to the Mac. Use your own SSH alias for `my-mac`. The file you name replaces `modes.json` on that Mac.

   ```bash
   scripts/push-modes.py --check modes.json
   scripts/push-modes.py my-mac modes.json
   ```

4. In Mac Modes, choose **Manage Switches…**, then **Review…** beside the switch. You can also choose the mode and review there.

To remove one, take it out of every profile, push, choose **Revoke Approval** from its **…** menu and delete its file on the Mac. A file that no profile uses never runs.

## Choose a type

Prefer them in this order: an official command, a Shortcut, then a menu item. Menu items depend on the app’s language and layout.

Keep Tailscale and ClashMac on their built-in settings. Files that name them are refused; use `order` (or the **Order** tab) to control when they run.

Every file needs `name` and `type`. The optional `timeoutSeconds`, 1–60 and 10 by default, limits each command and the wait for the new state. Unknown keys are rejected.

| `type` | On and off | Status | Example |
|---|---|---|---|
| `app` | Launches the app in the background, or asks it to quit | Whether it is running | [music.json](../examples/switches/music.json) |
| `command` | Runs the `on` or `off` command | Runs `status.command` and compares its result | [screenshot-thumbnail.json](../examples/switches/screenshot-thumbnail.json) |
| `menu` | Presses one menu item | The item’s check mark | [simulator-keyboard.json](../examples/switches/simulator-keyboard.json) |
| `shortcut` | Runs the named `on` or `off` shortcut | Runs `status.shortcut` and compares its text | [work-focus.json](../examples/switches/work-focus.json) |

- **`app`:** An app that stays open, for example to ask about unsaved work, counts as a failure. It is never force-quit.
- **`command`:** Write each command as a list, starting with the full path. Items are passed exactly as written, so `~`, `$HOME` and `*` are not expanded. Shells, `env`, `xargs`, `osascript` and `sudo` are refused, as are options that carry a password or token. `status.on` and `status.off` each need `output`, `exitCode` or both. `output` must equal everything printed, apart from surrounding spaces, and `exitCode` is 0 unless given. For a tool that prints JSON, `field` lists the keys leading to the value to compare.
- **`menu`:** Set `location` to `menuBar` for an app’s own menus or `statusItem` for its icon at the right of the menu bar. `path` lists the exact titles. Each must match once. The app must already be open, have one status item for `statusItem`, and show on and off as a check mark. Mac Modes needs Accessibility access.
- **`shortcut`:** Create all three shortcuts first and give each a unique name. The status shortcut must change nothing and end with **Stop and Output**, returning the `on` or `off` text.

The screenshot example needs the setting to exist, so change **Show Floating Thumbnail** once in Screenshot options first.

## How it runs

Mac Modes checks the status, skips a switch that is already right, changes it once, then waits for the new status. An unclear status is never changed. The first failure stops the remaining switches. See [How a switch runs](../README.md#how-a-switch-runs) for the order around Pause, Resume and Tailscale.

Nothing in a switch file runs at launch, on refresh or in the background, and that includes status checks. **Send Resume** checks them once more before sending to the first thread.

While `modes.json` is invalid, no external switch runs, even if the last valid modes are still in use.

## Read the status

**Switches** in the menu and **Manage Switches…** list every switch, with anything that needs attention first. The menu stops at 15. Opening either one never runs a switch or its status check.

| Status | Meaning |
|---|---|
| **On** or **Off** | For Tailscale, AC power and ClashMac, the current state |
| **On** or **Off** with **Last verified** | For your own switches, the result when you last chose a mode or sent Resume. It may have changed since. |
| **Not checked** | No usable result |
| **Unknown** | The last check gave no clear answer |
| **Needs review** | It can’t run until you allow it |
| **Unavailable** | Its file is missing or invalid |

**Target** appears when the active mode wants something other than the state shown. Results are discarded when you choose or clear a mode, edit or revoke the switch, wake the Mac or quit the app. Choose the mode again to check.

## Use ClashMac

Add `systemProxy` and `enhancedMode` to a profile, each `on`, `off` or `manual`. Leaving one out means `manual`. Turning one on needs the other set to `off`. [clashmac.json](../examples/clashmac.json) is a complete example.

If every profile leaves both out or on `manual`, Mac Modes doesn’t show, check or control ClashMac. Switching it needs Accessibility access.

The older `modes.json` format with only `home`, `stablePlace` and `onTheGo` settings still switches ClashMac.

## Approval

Before a switch first runs, Mac Modes shows its exact actions. Approval is tied to the file’s SHA-256, so any edit needs a new review. Revoke it at any time from its **…** menu in the manager. The push script never touches approvals.

Approval does not cover everything:

- It does not pin the app, command or shortcut behind the definition. A later update to those runs without a new review.
- Commands run as you, without Mac Modes’ environment variables. macOS may treat them as Mac Modes when checking privacy access, including Accessibility.
- `switch-trust.json` is readable and writable by other software running as you. It guards against unreviewed pushed files, not against malware already in your account.
- A timed-out command is stopped together with its child processes, unless they moved to another process group. A Shortcut may keep running after its command is stopped.

Never put credentials in a switch file. Use a command that reads them from its own storage.
