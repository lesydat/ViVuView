#!/usr/bin/env bash
# Package build/ViVuView.app into a DMG (drag-to-Applications layout).
# Runs Scripts/bundle.sh first; pass --no-build to package the existing .app as is.
# The app is ad-hoc signed only (no Developer ID, not notarized), see docs/TECH_SPEC.md §1.
#
#   Scripts/dmg.sh                    → build/ViVuView-<version>.dmg (universal)
#   Scripts/dmg.sh --arch arm64       → build/ViVuView-<version>-arm64.dmg (x86_64 likewise)
#   Scripts/dmg.sh --arch split       → both single-architecture DMGs, from one universal build
#   Scripts/dmg.sh --arch all         → all three: universal, arm64 and x86_64
#
# A DMG is named after the architectures its app actually holds: one architecture adds -<arch>.
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="ViVuView"
APP="build/$APP_NAME.app"

BUILD=1
ARCH="universal"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-build) BUILD=0; shift ;;
        --arch) ARCH="${2:-}"; shift 2 ;;
        *) echo "usage: $0 [--no-build] [--arch universal|arm64|x86_64|split|all]" >&2; exit 2 ;;
    esac
done
case "$ARCH" in
    universal|arm64|x86_64) TARGETS=("$ARCH") ;;
    split) TARGETS=(arm64 x86_64) ;;
    all) TARGETS=(universal arm64 x86_64) ;;
    *) echo "error: --arch takes universal, arm64, x86_64, split or all" >&2; exit 2 ;;
esac

if [[ "$BUILD" == 1 ]]; then
    # Always universal: each DMG thins its own copy, so one build serves every target.
    Scripts/bundle.sh
fi
if [[ ! -d "$APP" ]]; then
    echo "error: $APP not found (run Scripts/bundle.sh)" >&2
    exit 1
fi
codesign --verify --strict "$APP"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

for target in "${TARGETS[@]}"; do
    rm -rf "${STAGE:?}"/*
    echo "==> staging $APP_NAME $VERSION ($target)"
    # ditto keeps the code signature and extended attributes intact.
    ditto "$APP" "$STAGE/$APP_NAME.app"
    if [[ "$target" != universal ]]; then
        Scripts/thin.sh "$STAGE/$APP_NAME.app" "$target"
    fi
    ln -s /Applications "$STAGE/Applications"

    ARCHS=($(lipo -archs "$STAGE/$APP_NAME.app/Contents/MacOS/$APP_NAME"))
    if [[ ${#ARCHS[@]} == 1 ]]; then
        DMG="build/$APP_NAME-$VERSION-${ARCHS[0]}.dmg"
    else
        DMG="build/$APP_NAME-$VERSION.dmg"
    fi

    echo "==> hdiutil create $DMG"
    rm -f "$DMG"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
    hdiutil verify -quiet "$DMG"

    echo "==> done: $DMG ($(du -h "$DMG" | cut -f1 | tr -d ' '), ${ARCHS[*]})"
done
