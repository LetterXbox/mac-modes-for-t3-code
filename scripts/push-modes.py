#!/usr/bin/env python3
import argparse
import io
import json
import re
import subprocess
import sys
import tarfile
import unicodedata
from pathlib import Path

DEFAULT_FILE = Path(__file__).resolve().parents[1] / "modes.json"
SETTINGS = ("on", "off", "manual")
CHOICES = {
    "tailscale": SETTINGS,
    "systemProxy": SETTINGS,
    "enhancedMode": SETTINGS,
    "notify": ("pause", "resume", "none"),
}
CLASHMAC_KEYS = {"systemProxy", "enhancedMode"}
PROFILE_KEYS = {"id", "name", "symbol", "requiresAC", *CHOICES} - CLASHMAC_KEYS
LEGACY_CHOICES = {"home": ("on", "manual"), "stablePlace": ("on", "manual"), "onTheGo": ("off", "manual")}
HIDDEN_CATEGORIES = {"Cc", "Cf", "Cs", "Zl", "Zp"}
SWITCH_ID = re.compile(r"[a-z0-9][a-z0-9-]{0,63}")
SWITCH_KEYS = {
    "app": {"bundleID"},
    "command": {"status", "on", "off"},
    "menu": {"bundleID", "location", "path"},
    "shortcut": {"status", "on", "off"},
}
MAX_SWITCH_BYTES = 65536
LAUNCHERS = {
    "sh", "bash", "dash", "zsh", "ksh", "csh", "tcsh", "fish", "env", "xargs", "osascript", "sudo", "su", "doas",
}
BUILT_IN_NAMES = {"tailscale", "tailscale.app", "clashmac", "clashmac.app", "clashmaccli"}
BUILT_IN_BUNDLES = ("app.clashmac", "io.tailscale", "io.github.letterxbox.macmodes")
CREDENTIAL = re.compile(r"-.*(password|passphrase|token|secret|api[-_]?key)(=.*)?", re.IGNORECASE)


def unique_keys(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("Duplicate key")
    return result


def check_keys(value, required, optional, path):
    if not isinstance(value, dict):
        raise ValueError(f"{path} must be an object")
    if missing := required - value.keys():
        raise ValueError(f"{path} is missing {min(missing)}")
    if extra := value.keys() - required - optional:
        raise ValueError(f"{path} has an unsupported key {min(extra)}")


def check_choice(value, options, path):
    if not isinstance(value, str) or value not in options:
        raise ValueError(f"{path} must be one of {', '.join(options)}")


def has_hidden(text):
    return any(unicodedata.category(character) in HIDDEN_CATEGORIES for character in text)


def check_text(value, limit, path):
    if not isinstance(value, str) or not 1 <= len(value) <= limit or value != value.strip() or has_hidden(value):
        raise ValueError(f"{path} must be 1–{limit} visible characters without surrounding spaces")


def check_list(value, low, high, path):
    if not isinstance(value, list) or not low <= len(value) <= high:
        raise ValueError(f"{path} must list {low}–{high} items")


def check_switch_id(value, path):
    if not isinstance(value, str) or not SWITCH_ID.fullmatch(value):
        raise ValueError(f"{path} must be 1–64 lowercase letters, digits or -")


def check_switch_settings(settings, path):
    check_list(settings, 0, 12, path)
    for index, setting in enumerate(settings):
        check_keys(setting, {"id", "state"}, set(), f"{path}[{index}]")
        check_switch_id(setting["id"], f"{path}[{index}].id")
        check_choice(setting["state"], SETTINGS, f"{path}[{index}].state")
    if len({setting["id"] for setting in settings}) != len(settings):
        raise ValueError(f"{path} ids must be unique")


def check_bundle(value, path):
    if not isinstance(value, str) or len(value) > 155 or not re.fullmatch(r"[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+", value):
        raise ValueError(f"{path} must look like com.example.App")
    if any(value.lower() == name or value.lower().startswith(name + ".") for name in BUILT_IN_BUNDLES):
        raise ValueError(f"{path}: use the built-in settings for Tailscale and ClashMac. Mac Modes can't switch itself")


def check_command(command, path):
    check_list(command, 1, 32, path)
    if any(not isinstance(item, str) or len(item) > 1024 or has_hidden(item) for item in command):
        raise ValueError(f"{path} items must be text of up to 1024 visible characters")
    parts = command[0].lower().split("/")
    if len(parts) < 2 or parts[0] or any(part in ("", ".", "..") for part in parts[1:]):
        raise ValueError(f"{path} must start with an absolute executable path")
    if parts[-1] in LAUNCHERS:
        raise ValueError(f"{path} must call the tool directly, without a shell, env, xargs, osascript or sudo")
    if BUILT_IN_NAMES.intersection(parts):
        raise ValueError(f"{path}: use the built-in settings for Tailscale and ClashMac")
    if any(CREDENTIAL.fullmatch(item) for item in command[1:]):
        raise ValueError(f"{path}: keep credentials out of switch files")


def check_match(match, path):
    check_keys(match, set(), {"exitCode", "output"}, path)
    if not match:
        raise ValueError(f"{path} needs exitCode or output")
    code = match.get("exitCode", 0)
    if type(code) is not int or not 0 <= code <= 255:
        raise ValueError(f"{path}.exitCode must be 0–255")
    if "output" in match:
        check_text(match["output"], 1024, f"{path}.output")
    return code, match.get("output")


def check_command_status(status):
    check_keys(status, {"command", "on", "off"}, {"field"}, "status")
    check_command(status["command"], "status.command")
    on_code, on_output = check_match(status["on"], "status.on")
    off_code, off_output = check_match(status["off"], "status.off")
    if on_code == off_code and (on_output is None or off_output is None or on_output == off_output):
        raise ValueError("status.on and status.off must not match the same result")
    if "field" in status:
        check_list(status["field"], 1, 8, "status.field")
        for key in status["field"]:
            check_text(key, 80, "status.field")
        if on_output is None or off_output is None:
            raise ValueError("status.field needs output in status.on and status.off")


def check_shortcut_name(value, path):
    check_text(value, 120, path)
    if value.startswith("-"):
        raise ValueError(f"{path} can't start with -")


def validate_switch(definition):
    if not isinstance(definition, dict):
        raise ValueError("Expected a JSON object")
    kind = definition.get("type")
    check_choice(kind, tuple(SWITCH_KEYS), "type")
    check_keys(definition, {"name", "type"} | SWITCH_KEYS[kind], {"timeoutSeconds"}, "File")
    check_text(definition["name"], 40, "name")
    timeout = definition.get("timeoutSeconds", 10)
    if type(timeout) is not int or not 1 <= timeout <= 60:
        raise ValueError("timeoutSeconds must be from 1 to 60")
    if "bundleID" in definition:
        check_bundle(definition["bundleID"], "bundleID")
    if kind == "command":
        check_command_status(definition["status"])
        check_command(definition["on"], "on")
        check_command(definition["off"], "off")
    elif kind == "menu":
        check_choice(definition["location"], ("menuBar", "statusItem"), "location")
        check_list(definition["path"], 2 if definition["location"] == "menuBar" else 1, 8, "path")
        for title in definition["path"]:
            check_text(title, 120, "path")
    elif kind == "shortcut":
        status = definition["status"]
        check_keys(status, {"shortcut", "on", "off"}, set(), "status")
        for value, path in ((status["shortcut"], "status.shortcut"), (definition["on"], "on"), (definition["off"], "off")):
            check_shortcut_name(value, path)
        check_text(status["on"], 1024, "status.on")
        check_text(status["off"], 1024, "status.off")
        if status["on"] == status["off"]:
            raise ValueError("status.on and status.off must differ")


def default_order(profile):
    actions = []
    if profile["tailscale"] == "on":
        actions.append("tailscale")
    if profile["notify"] == "pause":
        actions.append("notify")
    for setting in profile.get("switches", []):
        if setting["state"] != "manual":
            actions.append(f"switch:{setting['id']}")
    if profile["notify"] == "resume":
        actions.append("notify")
    if profile["tailscale"] == "off":
        actions.append("tailscale")
    if profile.get("systemProxy", "manual") != "manual" or profile.get("enhancedMode", "manual") != "manual":
        actions.append("clashMac")
    return actions


def check_order(order, profile, path):
    if not isinstance(order, list):
        raise ValueError(f"{path} must be a list of action names")
    for index, entry in enumerate(order):
        if not isinstance(entry, str):
            raise ValueError(f"{path}[{index}] must be an action name")
        if entry in ("tailscale", "clashMac", "notify"):
            continue
        if not entry.startswith("switch:") or not SWITCH_ID.fullmatch(entry[len("switch:"):]):
            raise ValueError(f"{path}[{index}] is not a supported action name")
    expected = default_order(profile)
    if len(set(order)) != len(order) or set(order) != set(expected):
        raise ValueError(f"{path} must list each configured action once")


def order_warnings(settings):
    if not isinstance(settings, dict) or "profiles" not in settings:
        return []
    warnings = []
    for profile in settings["profiles"]:
        actions = profile.get("order")
        if actions is None:
            actions = default_order(profile)
        if "notify" not in actions or "tailscale" not in actions:
            continue
        notify_index = actions.index("notify")
        tailscale_index = actions.index("tailscale")
        if profile["notify"] == "pause" and profile["tailscale"] == "off" and tailscale_index < notify_index:
            warnings.append(
                f"{profile['name']}: Pause runs after Tailscale disconnects. T3 messages may fail to send."
            )
        elif profile["notify"] == "resume" and profile["tailscale"] == "on" and notify_index < tailscale_index:
            warnings.append(
                f"{profile['name']}: Resume runs before Tailscale connects. T3 messages will fail if Tailscale is off."
            )
        elif profile["notify"] == "pause" and profile["tailscale"] == "on" and notify_index < tailscale_index:
            warnings.append(
                f"{profile['name']}: Pause runs before Tailscale connects. T3 messages may fail if Tailscale is off."
            )
    return warnings


def check_profile(profile, path):
    check_keys(profile, PROFILE_KEYS, CLASHMAC_KEYS | {"switches", "order"}, path)
    for key, options in CHOICES.items():
        if key in profile:
            check_choice(profile[key], options, f"{path}.{key}")
    if type(profile["requiresAC"]) is not bool:
        raise ValueError(f"{path}.requiresAC must be true or false")
    if not isinstance(profile["id"], str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]{0,63}", profile["id"]):
        raise ValueError(f"{path}.id must be 1–64 letters, digits, _ or -, starting with a letter or digit")
    check_text(profile["name"], 40, f"{path}.name")
    symbol = profile["symbol"]
    if not isinstance(symbol, str) or len(symbol) > 80 or not re.fullmatch(r"[a-z0-9]+(\.[a-z0-9]+)*", symbol):
        raise ValueError(f"{path}.symbol must be an SF Symbol name")
    proxy, enhanced = (profile.get(key, "manual") for key in ("systemProxy", "enhancedMode"))
    if (proxy == "on" and enhanced != "off") or (enhanced == "on" and proxy != "off"):
        raise ValueError(f"{path}: systemProxy on needs enhancedMode off, and enhancedMode on needs systemProxy off")
    if profile["notify"] == "resume" and (not profile["requiresAC"] or profile["tailscale"] == "off"):
        raise ValueError(f"{path}: notify resume needs requiresAC true and tailscale on or manual")
    check_switch_settings(profile.get("switches", []), f"{path}.switches")
    if "order" in profile:
        check_order(profile["order"], profile, f"{path}.order")


def validate(settings):
    if isinstance(settings, dict) and "profiles" in settings:
        check_keys(settings, {"profiles"}, {"departureMinutes"}, "modes.json")
        profiles = settings["profiles"]
        if not isinstance(profiles, list) or not 1 <= len(profiles) <= 12:
            raise ValueError("profiles must list 1–12 profiles")
        for index, profile in enumerate(profiles):
            check_profile(profile, f"profiles[{index}]")
        if len({profile["id"] for profile in profiles}) != len(profiles):
            raise ValueError("Profile ids must be unique")
        if len({unicodedata.normalize("NFC", profile["name"]) for profile in profiles}) != len(profiles):
            raise ValueError("Profile names must be unique")
    else:
        check_keys(settings, LEGACY_CHOICES.keys(), {"departureMinutes"}, "modes.json")
        for key, options in LEGACY_CHOICES.items():
            check_choice(settings[key], options, key)
    minutes = settings.get("departureMinutes", [30])
    if (not isinstance(minutes, list) or not 1 <= len(minutes) <= 10
            or any(type(value) is not int or not 1 <= value <= 1440 for value in minutes)
            or len(set(minutes)) != len(minutes)):
        raise ValueError("departureMinutes needs 1–10 unique whole minutes from 1 to 1440")


def parse(data):
    return json.loads(data.decode("utf8"), object_pairs_hook=unique_keys)


def load_switch(path):
    try:
        if path.is_symlink() or not path.is_file():
            raise ValueError("missing or not a regular file")
        data = path.read_bytes()
        if len(data) > MAX_SWITCH_BYTES:
            raise ValueError("larger than 64 KB")
        check_switch_id(path.stem, "File name")
        validate_switch(parse(data))
    except (OSError, ValueError) as error:
        raise ValueError(f"switches/{path.name}: {error}") from error
    return data


def load(path):
    settings = parse(path.read_bytes())
    validate(settings)
    ids = dict.fromkeys(
        setting["id"] for profile in settings.get("profiles", []) for setting in profile.get("switches", [])
    )
    return settings, {name: load_switch(path.parent / "switches" / f"{name}.json") for name in ids}


def check_unused_switches(path, switches):
    for candidate in sorted((path.parent / "switches").glob("*.json")):
        if candidate.stem not in switches:
            load_switch(candidate)


def push(host, settings, switches):
    files = {f"switches/{name}.json": data for name, data in switches.items()}
    files["modes.json"] = (json.dumps(settings, indent=2) + "\n").encode()
    archive = io.BytesIO()
    with tarfile.open(fileobj=archive, mode="w", format=tarfile.USTAR_FORMAT) as bundle:
        for name, data in files.items():
            entry = tarfile.TarInfo(name)
            entry.size = len(data)
            entry.mode = 0o600
            bundle.addfile(entry, io.BytesIO(data))
    expected = b"".join(files.values())
    names = " ".join(files)
    remote = f"""
set -eu
umask 077
cd "$HOME/Library/Application Support"
mkdir -p MacModes
test ! -L MacModes
cd MacModes
test ! -L switches
mkdir -p switches
for name in {names}; do test ! -d "$name"; done
stage=$(mktemp -d .push.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
tar -x -f - -C "$stage"
test "$(cd "$stage" && cat {names} | wc -c | tr -d ' ')" = {len(expected)}
for name in {names}; do mv -f "$stage/$name" "$name"; done
cat {names}
"""
    result = subprocess.run(
        ["ssh", "-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes", "-oClearAllForwardings=yes",
         "-oForwardAgent=no", "-oConnectTimeout=10", "--", host, remote],
        input=archive.getvalue(), stdout=subprocess.PIPE, check=True,
    )
    if result.stdout != expected:
        raise SystemExit("Could not verify the files on the Mac")
    print(f"Verified {', '.join(files)}. Reopen the Mac Modes menu to load them.")
    if switches:
        print("New or changed switches run only after you allow them in Mac Modes.")


def main():
    parser = argparse.ArgumentParser(description="Update Mac Modes and the switches it uses on an SSH host")
    parser.add_argument("host", nargs="?", help="SSH config alias")
    parser.add_argument("file", type=Path, nargs="?", help="modes file that replaces the one on the host")
    parser.add_argument("--check", type=Path, nargs="?", const=DEFAULT_FILE, metavar="FILE",
                        help="validate a file and the switches folder beside it without connecting")
    args = parser.parse_args()
    if (args.check is None) == (args.host is None):
        parser.error("Give an SSH host alias or --check, not both")
    if args.host is not None and args.file is None:
        parser.error("Name the modes file to push. It replaces the one on the Mac")
    if args.host is not None and not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", args.host):
        parser.error("Expected an SSH host alias")
    path = args.file if args.check is None else args.check
    try:
        settings, switches = load(path)
        if args.check is not None:
            check_unused_switches(path, switches)
    except (OSError, ValueError) as error:
        parser.error(f"{path}: {error}")
    for warning in order_warnings(settings):
        print(f"Warning: {warning}", file=sys.stderr)
    if args.check is not None:
        print(f"{path} is valid")
    else:
        push(args.host, settings, switches)


if __name__ == "__main__":
    main()
