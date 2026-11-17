#!/usr/bin/env bash
# Package build/ViVuView.app into build/ViVuView-<version>.dmg (drag-to-Applications layout).
# Runs Scripts/bundle.sh first; pass --no-build to package the existing .app as is.
# The app is ad-hoc signed only (no Developer ID, not notarized), see docs/TECH_SPEC.md §1.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="ViVuView"
APP="build/$APP_NAME.app"

BUILD=1
for arg in "$@"; do
    case "$arg" in
        --no-build) BUILD=0 ;;
        *) echo "usage: $0 [--no-build]" >&2; exit 2 ;;
    esac
done

if [[ "$BUILD" == 1 ]]; then
    Scripts/bundle.sh
fi
if [[ ! -d "$APP" ]]; then
    echo "error: $APP not found (run Scripts/bundle.sh)" >&2
    exit 1
fi
codesign --verify --strict "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/$APP_NAME-$VERSION.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

echo "==> staging $APP_NAME $VERSION"
# ditto keeps the code signature and extended attributes intact.
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"

echo "==> hdiutil create $DMG"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
hdiutil verify -quiet "$DMG"

echo "==> done: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '))"
