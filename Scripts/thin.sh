#!/usr/bin/env bash
# Thin a universal ViVuView.app to one architecture in place, then sign it again (ad-hoc): lipo invalidates the
# signature. Used by bundle.sh --arch and dmg.sh --arch, docs/TECH_SPEC.md §1.
#
#   Scripts/thin.sh <path to .app> arm64|x86_64
set -euo pipefail

APP="${1:?usage: $0 <app> arm64|x86_64}"
ARCH="${2:?usage: $0 <app> arm64|x86_64}"
case "$ARCH" in
    arm64|x86_64) ;;
    *) echo "error: unknown architecture $ARCH (arm64 or x86_64)" >&2; exit 2 ;;
esac

EXE="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
ARCHS="$(lipo -archs "$EXE")"
if [[ "$ARCHS" == "$ARCH" ]]; then
    exit 0
fi
if [[ " $ARCHS " != *" $ARCH "* ]]; then
    echo "error: $EXE has no $ARCH slice ($ARCHS)" >&2
    exit 1
fi

lipo -thin "$ARCH" "$EXE" -output "$EXE.thin"
mv "$EXE.thin" "$EXE"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
if [[ "$(lipo -archs "$EXE")" != "$ARCH" ]]; then
    echo "error: thinning $EXE to $ARCH failed" >&2
    exit 1
fi
echo "==> thinned to $ARCH: $APP"
