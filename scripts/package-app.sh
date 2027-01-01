#!/usr/bin/env bash
set -euo pipefail

usage() {
    echo "usage: scripts/package-app.sh [--ad-hoc] [--output-dir DIR] [--scratch-path DIR] <version> [build-number]" >&2
    exit 1
}

AD_HOC=0
OUTPUT_DIR=""
SCRATCH_PATH=""

while [ "$#" -gt 0 ]; do
    case "$1" in
        --ad-hoc)
            AD_HOC=1
            shift
            ;;
        --output-dir)
            [ "$#" -ge 2 ] || usage
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --scratch-path)
            [ "$#" -ge 2 ] || usage
            SCRATCH_PATH="$2"
            shift 2
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "error: unknown option $1" >&2
            usage
            ;;
        *)
            break
            ;;
    esac
done

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
VERSION="$1"
BUILD_NUMBER="${2:-1}"

if ! [[ "$VERSION" =~ ^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(-(alpha|beta|rc)\.[1-9][0-9]{0,3})?$ ]]; then
    echo "error: version must look like 0.1.0" >&2
    exit 1
fi
if ! [[ "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,8}(\.[0-9]{1,9}){0,2}$ ]]; then
    echo "error: build number must be a positive integer" >&2
    exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE_ID="${MACMODES_BUNDLE_ID:-io.github.letterxbox.MacModes}"
SIGN_IDENTITY="${MACMODES_SIGN_IDENTITY:-}"
MIN_MACOS="15.0"
MIN_MACOS_PATTERN="${MIN_MACOS//./\\.}"

if [ -z "$SCRATCH_PATH" ]; then
    SCRATCH_PATH="$ROOT/.build/package-scratch"
fi
if [ -z "$OUTPUT_DIR" ]; then
    OUTPUT_DIR="$ROOT/outputs"
fi

WORK="$SCRATCH_PATH/work"
ICONSET="$WORK/AppIcon.iconset"
APP="$OUTPUT_DIR/MacModes.app"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SDK_PATTERN="${SDK_VERSION//./\\.}"

cleanup() {
    rm -rf "$WORK"
}
trap cleanup EXIT

rm -rf "$WORK" "$APP"
mkdir -p "$WORK" "$OUTPUT_DIR"
chmod 700 "$WORK"

if [ "$AD_HOC" -eq 0 ] && [ -z "$SIGN_IDENTITY" ]; then
    id_log="$WORK/identities.private"
    (umask 077; : > "$id_log")
    if ! security find-identity -v -p codesigning >"$id_log" 2>&1; then
        echo "error: signing identity lookup failed (check login keychain access)" >&2
        exit 1
    fi
    dev_id_matches="$(awk '
        /"Developer ID Application:/ {
            if (match($0, /"[^"]+"/)) {
                print $2
            }
        }
    ' "$id_log")"
    rm -f "$id_log"
    match_count="$(printf '%s\n' "$dev_id_matches" | sed '/^$/d' | wc -l | tr -d ' ')"
    if [ "$match_count" -ne 1 ]; then
        echo "error: expected exactly 1 Developer ID Application identity (found $match_count); pass MACMODES_SIGN_IDENTITY or --ad-hoc" >&2
        exit 1
    fi
    SIGN_IDENTITY="$(printf '%s\n' "$dev_id_matches" | head -n 1)"
fi

if [ "$AD_HOC" -eq 0 ] && [ "$SIGN_IDENTITY" = "-" ]; then
    echo "error: use --ad-hoc for ad-hoc signing instead of setting MACMODES_SIGN_IDENTITY='-'" >&2
    exit 1
fi

echo "==> Building Release (arm64)"
swift build \
    --package-path "$ROOT" \
    --scratch-path "$SCRATCH_PATH" \
    -c release \
    --arch arm64

BIN_DIR="$(swift build --package-path "$ROOT" --scratch-path "$SCRATCH_PATH" -c release --arch arm64 --show-bin-path)"
BUILT_BIN="$BIN_DIR/MacModes"
if [ ! -x "$BUILT_BIN" ]; then
    echo "error: built binary missing at $BUILT_BIN" >&2
    exit 1
fi

echo "==> Generating AppIcon.icns"
swift "$ROOT/scripts/generate-app-icon.swift" "$ICONSET"
umask 022
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "==> Assembling $APP"
ditto "$BUILT_BIN" "$APP/Contents/MacOS/MacModes"

vtool -set-build-version macos "$MIN_MACOS" "$SDK_VERSION" -replace \
    -output "$WORK/MacModes.retagged" "$APP/Contents/MacOS/MacModes"
mv "$WORK/MacModes.retagged" "$APP/Contents/MacOS/MacModes"
chmod 755 "$APP/Contents/MacOS/MacModes"

cp "$ROOT/docs/Sparkle-LICENSE.txt" "$APP/Contents/Resources/"
binary="$APP/Contents/MacOS/MacModes"
rpaths() {
    otool -l "$binary" | awk '/cmd LC_RPATH/ { getline; getline; sub(/^ *path /, ""); sub(/ \(offset .*/, ""); print }'
}
paths="$(rpaths)"
while IFS= read -r path; do
    case "$path" in
        /usr/lib/swift|@executable_path/../Frameworks) ;;
        *) install_name_tool -delete_rpath "$path" "$binary" ;;
    esac
done <<< "$paths"
paths="$(rpaths)"
if ! grep -Fxq '@executable_path/../Frameworks' <<< "$paths" ||
    grep -Fvx -e '/usr/lib/swift' -e '@executable_path/../Frameworks' <<< "$paths" >/dev/null; then
    echo "error: unexpected runtime search paths" >&2
    exit 1
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>MacModes</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Mac Modes</string>
    <key>CFBundleDisplayName</key><string>Mac Modes</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>SUFeedURL</key><string>https://github.com/LetterXbox/mac-modes-for-t3-code/releases/latest/download/appcast.xml</string>
    <key>SUPublicEDKey</key><string>tQTfwU8Qz+e5ru1L8woDRTTOLxvBJ3kYy6qL7sVNQII=</string>
    <key>SURequireSignedFeed</key><true/>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SUEnableAutomaticChecks</key><false/>
    <key>SUAutomaticallyUpdate</key><false/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
    <key>LSUIElement</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null
printf 'APPL????' > "$APP/Contents/PkgInfo"

unexpected_macho=()
while IFS= read -r -d '' candidate; do
    if [ "$candidate" = "$APP/Contents/MacOS/MacModes" ]; then
        continue
    fi
    if file -b "$candidate" | grep -q 'Mach-O'; then
        unexpected_macho+=("$candidate")
    fi
done < <(find "$APP/Contents" -type f -print0)
if [ "${#unexpected_macho[@]}" -gt 0 ]; then
    echo "error: unexpected nested Mach-O binaries found inside $APP" >&2
    exit 1
fi

sign_log="$WORK/codesign.private"
verify_log="$WORK/verify.private"
info_log="$WORK/signinfo.private"
(
    umask 077
    touch "$sign_log" "$verify_log" "$info_log"
)

FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$FRAMEWORK"
SPARKLE="$FRAMEWORK/Versions/B"
test "$(plutil -extract CFBundleShortVersionString raw "$SPARKLE/Resources/Info.plist")" = "2.11.2"
otool -L "$APP/Contents/MacOS/MacModes" | grep -F '@rpath/Sparkle.framework/Versions/B/Sparkle ' >/dev/null

if [ "$AD_HOC" -eq 0 ]; then
    for item in "$SPARKLE/XPCServices/Installer.xpc" "$SPARKLE/XPCServices/Downloader.xpc" \
        "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$FRAMEWORK"; do
        options=(--force --options runtime --timestamp)
        if [[ "$item" == */Downloader.xpc ]]; then
            options+=(--preserve-metadata=entitlements)
        fi
        if ! codesign "${options[@]}" \
            --sign "$SIGN_IDENTITY" "$item" >>"$sign_log" 2>&1; then
            echo "error: Sparkle signing failed for $(basename "$item")" >&2
            exit 1
        fi
    done
    echo "==> Signing $APP (Developer ID + Hardened Runtime)"
    if ! codesign --force --options runtime --timestamp \
        --sign "$SIGN_IDENTITY" \
        "$APP" >"$sign_log" 2>&1; then
        if grep -qi 'errSecInternalComponent\|User interaction is not allowed\|keychain' "$sign_log"; then
            echo "error: codesign failed (keychain locked or user interaction required)" >&2
        elif grep -qi 'ambiguous\|no identity found' "$sign_log"; then
            echo "error: codesign failed (signing identity unavailable or ambiguous)" >&2
        elif grep -qi 'timestamp' "$sign_log"; then
            echo "error: codesign failed (timestamp service unavailable)" >&2
        else
            echo "error: codesign failed (check Developer ID signing environment)" >&2
        fi
        exit 1
    fi
    if ! codesign --verify --deep --strict "$APP" >"$verify_log" 2>&1; then
        echo "error: codesign strict verification failed" >&2
        exit 1
    fi
    if ! codesign -dvv "$APP" >"$info_log" 2>&1; then
        echo "error: codesign metadata inspection failed" >&2
        exit 1
    fi
    if ! grep -Eq '^CodeDirectory .*flags=.*\bruntime\b' "$info_log"; then
        echo "error: Hardened Runtime flag missing from signed app" >&2
        exit 1
    fi
    if ! grep -q '^Timestamp=' "$info_log"; then
        echo "error: secure timestamp missing from signed app" >&2
        exit 1
    fi
    if ! grep -q '^Authority=Developer ID Application:' "$info_log"; then
        echo "error: expected Developer ID Application signature" >&2
        exit 1
    fi
else
    echo "==> Ad-hoc signing $APP"
    if ! codesign --force --sign - --timestamp=none "$APP" >"$sign_log" 2>&1; then
        echo "error: ad-hoc codesign failed" >&2
        exit 1
    fi
    if ! codesign --verify --deep --strict "$APP" >"$verify_log" 2>&1; then
        echo "error: ad-hoc codesign verification failed" >&2
        exit 1
    fi
fi

for entry in "$APP" "$APP/Contents" "$APP/Contents/MacOS" "$APP/Contents/Resources" \
    "$APP/Contents/_CodeSignature" "$APP/Contents/MacOS/MacModes"; do
    if [ "$(stat -f '%Lp' "$entry")" != 755 ]; then
        echo "error: expected 0755 for $entry" >&2
        exit 1
    fi
done
for entry in "$APP/Contents/Info.plist" "$APP/Contents/PkgInfo" \
    "$APP/Contents/Resources/AppIcon.icns" "$APP/Contents/_CodeSignature/CodeResources"; do
    if [ "$(stat -f '%Lp' "$entry")" != 644 ]; then
        echo "error: expected 0644 for $entry" >&2
        exit 1
    fi
done

build_info="$(vtool -arch arm64 -show-build "$APP/Contents/MacOS/MacModes")"
if ! grep -Eq "^ *minos $MIN_MACOS_PATTERN\$" <<<"$build_info" || ! grep -Eq "^ *sdk $SDK_PATTERN\$" <<<"$build_info"; then
    echo "error: binary minos/sdk verification failed" >&2
    exit 1
fi

lsui="$(plutil -extract LSUIElement raw "$APP/Contents/Info.plist")"
if [ "$lsui" != "true" ]; then
    echo "error: LSUIElement must be true" >&2
    exit 1
fi

echo "==> Packaged and verified $APP (version $VERSION build $BUILD_NUMBER)"
