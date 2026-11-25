#!/usr/bin/env bash
# Write the Homebrew cask for the DMG that Scripts/dmg.sh made, for a personal tap (repo homebrew-vivuview).
# The app is ad-hoc signed and not notarized, so homebrew/cask will not take it; the cask clears the quarantine
# flag in postflight instead. See docs/TECH_SPEC.md §1.
#
#   Scripts/cask.sh                 → build/vivuview.rb
#   Scripts/cask.sh --tap <dir>     → <dir>/Casks/vivuview.rb (a local clone of the tap repo)
#
# The DMG must be uploaded as a GitHub release asset at the URL in the cask (tag v<version>).
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="ViVuView"
APP="build/$APP_NAME.app"
TAP_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tap) TAP_DIR="${2:?--tap needs a directory}"; shift 2 ;;
        *) echo "usage: $0 [--tap <dir>]" >&2; exit 2 ;;
    esac
done

if [[ ! -d "$APP" ]]; then
    echo "error: $APP not found (run Scripts/dmg.sh)" >&2
    exit 1
fi
PLIST="$APP/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
DMG="build/$APP_NAME-$VERSION.dmg"
if [[ ! -f "$DMG" ]]; then
    echo "error: $DMG not found (run Scripts/dmg.sh)" >&2
    exit 1
fi
SHA256="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"

# github.com/<owner>/<repo> from the origin remote (ssh or https form).
REMOTE="$(git remote get-url origin)"
SLUG="$(sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##' <<<"$REMOTE")"
if [[ "$SLUG" == "$REMOTE" || "$SLUG" != */* ]]; then
    echo "error: origin is not a GitHub remote: $REMOTE" >&2
    exit 1
fi

if [[ -n "$TAP_DIR" ]]; then
    mkdir -p "$TAP_DIR/Casks"
    OUT="$TAP_DIR/Casks/vivuview.rb"
else
    OUT="build/vivuview.rb"
fi

cat > "$OUT" <<CASK
cask "vivuview" do
  version "$VERSION"
  sha256 "$SHA256"

  url "https://github.com/$SLUG/releases/download/v#{version}/$APP_NAME-#{version}.dmg"
  name "$APP_NAME"
  desc "Fast image viewer that opens multi-gigabyte images"
  homepage "https://github.com/$SLUG"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "$APP_NAME.app"

  # Ad-hoc signed, not notarized: without this Gatekeeper blocks the first launch.
  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/$APP_NAME.app"]
  end

  zap trash: [
    "~/Library/Caches/$BUNDLE_ID",
    "~/Library/Preferences/$BUNDLE_ID*.plist",
    "~/Library/Saved Application State/$BUNDLE_ID.savedState",
  ]
end
CASK

echo "==> $OUT ($APP_NAME $VERSION, sha256 $SHA256)"
