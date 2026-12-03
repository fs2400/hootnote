#!/bin/bash
# Builds Hootnote.app and installs it in /Applications.
#   scripts/build_app.sh             build + install
#   scripts/build_app.sh --no-install
# The icons come from the logo artwork, Resources/HootnoteLogo.png. After changing it, regenerate them with:
#   swift scripts/make_icon.swift /tmp/hootnote-icon && iconutil -c icns /tmp/hootnote-icon/AppIcon.iconset -o Resources/AppIcon.icns
#   cp /tmp/hootnote-icon/MenuBarOwl.png Resources/
# then re-embed provenance: ~/.claude/skills/impeccable/scripts/bin/darwin-arm64/impeccable embed-prompt Resources/MenuBarOwl.png --prompt "Origin: the dark linework of Resources/HootnoteLogo.png, cut out by scripts/make_icon.swift"
set -euo pipefail
cd "$(dirname "$0")/.."

# Without Xcode, the newest SDK in the Command Line Tools may not build SwiftUI's @State
# ("plugin for module 'SwiftUIMacros' not found"). Then use the newest installed SDK that does.
# An SDKROOT you set yourself is used as is.
pick_sdk() {
    local probe sdk
    probe="$(mktemp -d)"
    printf 'import SwiftUI\nstruct Probe: View {\n    @State private var on = false\n    var body: some View { Color.clear.onAppear { on = true } }\n}\n' > "$probe/probe.swift"
    if ! xcrun swiftc -typecheck "$probe/probe.swift" >/dev/null 2>&1; then
        while IFS= read -r sdk; do
            [ -L "$sdk" ] && continue
            if SDKROOT="$sdk" xcrun swiftc -typecheck "$probe/probe.swift" >/dev/null 2>&1; then
                export SDKROOT="$sdk"
                echo "The default macOS SDK can't build SwiftUI without Xcode; building with $(basename "$sdk")."
                break
            fi
        done < <(ls -d "$(xcode-select -p)"/SDKs/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV)
        [ -n "${SDKROOT:-}" ] || echo "No installed macOS SDK builds SwiftUI without Xcode. Install Xcode, or set SDKROOT."
    fi
    rm -rf "$probe"
}
[ -n "${SDKROOT:-}" ] || pick_sdk

# Cloud-synced folders (OneDrive, Dropbox, Google Drive, iCloud Drive) lock files while the build
# writes them, which breaks SwiftPM's build database ("disk I/O error"). Build outside them.
case "$PWD" in
    */Library/CloudStorage/*|*/Library/Mobile\ Documents/*) SCRATCH="$HOME/Library/Caches/Hootnote/.build" ;;
    *) SCRATCH=".build" ;;
esac

swift build -c release --scratch-path "$SCRATCH"
BIN="$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)"

APP="build/Hootnote.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Hootnote" "$APP/Contents/MacOS/Hootnote"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarOwl.png Resources/HootnoteLogo.png Resources/NotetakerAvatar.png "$APP/Contents/Resources/"
for bundle in "$BIN"/*.bundle; do
    [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done

# The notetaker's join helper (a Node script and the playwright-core package it runs with). Building it
# needs npm. Without npm the app is built without it, and the notetaker says so when asked to join;
# recording doesn't need it.
if command -v npm >/dev/null; then
    scripts/build_notetaker_join.sh "$APP/Contents/Resources/NotetakerJoin"
else
    echo "npm not found: building without the notetaker's join helper. Install Node.js to include it."
fi

# A stable signing identity keeps macOS permissions (mic, system audio, accessibility) across rebuilds.
IDENTITY="${SIGN_IDENTITY:-Whisper Transcription Local Signing}"
if security find-identity -v -p codesigning | grep -q "\"$IDENTITY\""; then
    codesign --force --deep --sign "$IDENTITY" --identifier com.local.Hootnote "$APP"
else
    echo "Signing identity \"$IDENTITY\" not found; signing ad-hoc."
    codesign --force --deep --sign - --identifier com.local.Hootnote "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP"

if [ "${1:-}" != "--no-install" ]; then
    # Ask the running app to quit (it finishes saving first). Never killed: it may be recording.
    for id in com.local.Hootnote com.local.MeetingScribe; do
        osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true
    done
    osascript -e 'tell application "Hootnote" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 15); do pgrep -x Hootnote >/dev/null || break; sleep 1; done
    if pgrep -x Hootnote >/dev/null; then
        echo "Hootnote is still running (recording or busy?). Installing anyway; quit and reopen it to load this build."
    fi
    rm -rf /Applications/Hootnote.app
    cp -R "$APP" /Applications/
    echo "Installed /Applications/Hootnote.app"
    # The app was called MeetingScribe before; move that copy to the Trash (recoverable).
    if [ -d /Applications/MeetingScribe.app ]; then
        mv /Applications/MeetingScribe.app "$HOME/.Trash/MeetingScribe $(date +%Y%m%d-%H%M%S).app" && echo "Moved the old MeetingScribe.app to the Trash"
    fi
fi
