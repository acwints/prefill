#!/bin/bash
# Builds Prefill.app and installs it to ~/Applications (or INSTALL_DIR).
# Environment overrides for open-source contributors / CI releases:
#   BUNDLE_ID     - override CFBundleIdentifier (default: Info.plist value)
#   SIGN_IDENTITY - override codesign identity (default: first Apple Development cert, else ad-hoc "-")
#   INSTALL_DIR   - install destination (default: ~/Applications; set SKIP_INSTALL=1 for CI)
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

# Stage and sign outside iCloud-synced folders (e.g. ~/Documents) so FileProvider xattrs never break codesign.
STAGE=$(mktemp -d /tmp/prefill-build.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Prefill.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/Prefill.icns "$APP/Contents/Resources/Prefill.icns"
cp .build/release/Prefill "$APP/Contents/MacOS/Prefill"
cp Info.plist "$APP/Contents/Info.plist"

if [[ -n "${BUNDLE_ID:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
fi

xattr -cr "$APP"

# A stable signing identity keeps Accessibility permission across rebuilds.
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}' || true)
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"

if [[ "${SKIP_INSTALL:-0}" == "1" ]]; then
  # Only release builds keep a copy in the repo; replacing it repeatedly inside an iCloud-synced
  # folder leaves "Prefill 2.app"-style duplicates that macOS then lists in Privacy settings.
  mkdir -p build
  rm -rf build/Prefill.app
  ditto "$APP" build/Prefill.app
  echo "Built build/Prefill.app (signed: ${SIGN_IDENTITY:-ad-hoc})"
  exit 0
fi

DEST="${INSTALL_DIR:-$HOME/Applications}"
mkdir -p "$DEST"
pkill -x Prefill 2>/dev/null || true
rm -rf "$DEST/Prefill.app"
ditto "$APP" "$DEST/Prefill.app"
echo "Installed $DEST/Prefill.app (signed: ${SIGN_IDENTITY:-ad-hoc})"
