#!/bin/bash
# Builds build/Snitch.app or installs directly into /Applications.
#
#   ./scripts/build.sh              build and sign
#   ./scripts/build.sh --install    also copy to /Applications and start it
#   ./scripts/build.sh --zip        also make build/Snitch.zip for sharing
#   ./scripts/build.sh --universal  build for Apple silicon and Intel
#
# Signing: uses the self-signed "Snitch Dev" identity (created on first run).
# Set SNITCH_SIGN_IDENTITY to a "Developer ID Application: …" identity to
# sign for notarized distribution, or to "-" for a throwaway ad-hoc signature.
set -euo pipefail
cd "$(dirname "$0")/.."

INSTALL=0; ZIP=0; UNIVERSAL=0
for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=1 ;;
        --zip) ZIP=1 ;;
        --universal) UNIVERSAL=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

APP="build/Snitch.app"
if [[ $INSTALL == 1 ]]; then
    STAGING="$(mktemp -d "${TMPDIR:-/tmp}/snitch-install.XXXXXX")"
    trap 'rm -rf "$STAGING"' EXIT
    APP="$STAGING/Snitch.app"
fi
KEYCHAIN="$HOME/Library/Keychains/snitch-signing.keychain-db"
IDENTITY="${SNITCH_SIGN_IDENTITY:-Snitch Dev}"

echo "==> Compiling"
if [[ $UNIVERSAL == 1 ]]; then
    swift build -c release --arch arm64 --arch x86_64
    BINARY="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Snitch"
else
    swift build -c release
    BINARY="$(swift build -c release --show-bin-path)/Snitch"
fi

[[ -f Resources/AppIcon.icns ]] || swift scripts/make-icon.swift

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Snitch"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

echo "==> Signing as \"$IDENTITY\""
if [[ "$IDENTITY" == "Snitch Dev" ]]; then
    ./scripts/make-cert.sh
    security unlock-keychain -p snitch "$KEYCHAIN"
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --identifier com.tonevim.Snitch "$APP"
elif [[ "$IDENTITY" == "-" ]]; then
    codesign --force --sign - --identifier com.tonevim.Snitch "$APP"
else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" --identifier com.tonevim.Snitch "$APP"
fi
codesign --verify --strict "$APP"

if [[ $ZIP == 1 ]]; then
    echo "==> Zipping"
    mkdir -p build
    ditto -c -k --keepParent "$APP" build/Snitch.zip
    echo "build/Snitch.zip"
fi

if [[ $INSTALL == 1 ]]; then
    echo "==> Installing to /Applications"
    osascript -e 'tell application id "com.tonevim.Snitch" to quit' >/dev/null 2>&1 || true
    pkill -x Snitch 2>/dev/null || true
    sleep 0.5
    rm -rf /Applications/Snitch.app
    ditto "$APP" /Applications/Snitch.app
    # Keep links and login items pointing at the installed copy only.
    LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
    "$LSREGISTER" -f /Applications/Snitch.app >/dev/null 2>&1 || true
    open /Applications/Snitch.app
    echo "Snitch is running — look for the viewfinder icon in the menu bar."
else
    echo "Done: $APP"
fi
