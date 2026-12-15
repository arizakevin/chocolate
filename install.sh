#!/bin/zsh
# Builds a Release copy, replaces /Applications/Chocolate.app and starts it. Afterwards the installed copy is the
# only one on this Mac: the build copy is unregistered and deleted, so Finder, Spotlight, the login item and the
# helper registration cannot pick a stale one. Same pattern as the other MacUtilities apps.
#
#   ./install.sh            install and start
#   ./install.sh --no-open  install only (use when an agent runs it: an app started from an agent's
#                           terminal can get its menu-bar icon blocked, see the MacUtilities README)
#
# Builds in Xcode's default DerivedData, so the intermediates are reused between builds; only the built
# app is deleted afterwards.
set -euo pipefail
cd "$(dirname "$0")"
OPEN=1
[[ "${1:-}" == "--no-open" ]] && OPEN=0
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

xcodegen generate >/dev/null
# Sign with the Mac's Apple Development certificate. The helper only trusts an app signed by the same team,
# so an ad-hoc build runs but cannot use lid-closed mode. The identity is read here, never written to a file.
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
[[ -z "$IDENTITY" ]] && echo "No Apple Development certificate: signing ad-hoc; lid-closed mode will not work." >&2
# A new build number every time, so the app can tell that the running helper is an older build and restart it.
BUILD_NUMBER=$(date +%Y%m%d%H%M%S)
ARGS=(-project Chocolate.xcodeproj -scheme Chocolate -configuration Release -destination "generic/platform=macOS")
xcodebuild "${ARGS[@]}" CODE_SIGN_IDENTITY="${IDENTITY:--}" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" build -quiet
PRODUCTS=$(xcodebuild "${ARGS[@]}" -showBuildSettings 2>/dev/null | awk '/ BUILT_PRODUCTS_DIR =/ {print $3; exit}')
BUILT="$PRODUCTS/Chocolate.app"

# Quitting turns lid-closed mode off (the helper also clears it when the app's connection closes).
for id in com.chelonelabs.chocolate local.chocolate.app; do osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true; done
for _ in {1..20}; do pgrep -x Chocolate >/dev/null || break; sleep 0.3; done
pkill -x Chocolate 2>/dev/null || true
rm -rf /Applications/Chocolate.app
ditto "$BUILT" /Applications/Chocolate.app

# Leave only the installed copy: this build, and any Debug build Xcode left in its default DerivedData.
for app in "$BUILT" ~/Library/Developer/Xcode/DerivedData/Chocolate-*/Build/Products/*/Chocolate.app(N); do
  "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
  rm -rf "$app"
done
rm -f "$PRODUCTS/ChocolateHelper"   # the helper's standalone build copy; the installed one is inside the app
"$LSREGISTER" -f /Applications/Chocolate.app >/dev/null 2>&1 || true

# The `chocolate` command for the terminal.
mkdir -p ~/.local/bin
ln -sf /Applications/Chocolate.app/Contents/Resources/chocolate ~/.local/bin/chocolate

if (( OPEN )); then
  open /Applications/Chocolate.app 2>/dev/null || { sleep 3; open /Applications/Chocolate.app; }
  echo "Installed and started /Applications/Chocolate.app (build $BUILD_NUMBER)"
else
  echo "Installed /Applications/Chocolate.app (build $BUILD_NUMBER, not started)"
fi
