#!/bin/bash
# Builds "Hand Control.app" from source.
# Needs only Apple's Command Line Tools (swiftc). No pip, no internet.
#
# Usage:  ./build.sh            run the gesture tests and build build/Hand Control.app
#         ./build.sh --install  also copy it into ~/Applications
set -euo pipefail
cd "$(dirname "$0")"
OUT="$PWD/build"
APP="$OUT/Hand Control.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ running gesture tests"
swiftc -O -swift-version 5 Sources/GestureEngine.swift Sources/OneEuro.swift Tests/main.swift -o "$OUT/gesture_tests"
"$OUT/gesture_tests" | tail -1

echo "→ compiling app"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
  Sources/GestureEngine.swift Sources/OneEuro.swift Sources/VisionTracker.swift Sources/Camera.swift \
  Sources/Actions.swift Sources/WebServer.swift Sources/main.swift \
  -o "$APP/Contents/MacOS/HandControl"

cp Info.plist "$APP/Contents/Info.plist"
cp -R web "$APP/Contents/Resources/web"
[ -f AppIcon.icns ] && cp AppIcon.icns "$APP/Contents/Resources/" && /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" || true

# Ad-hoc signature (or set HAND_CONTROL_SIGN_IDENTITY to a signing identity in your keychain).
codesign --force --deep --sign "${HAND_CONTROL_SIGN_IDENTITY:--}" --identifier com.codie.handcontrol "$APP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  osascript -e 'tell application id "com.codie.handcontrol" to quit' 2>/dev/null || true
  sleep 1
  [ -d "$HOME/Applications/Hand Control.app" ] && mv "$HOME/Applications/Hand Control.app" "$HOME/.Trash/Hand Control $(date +%s).app"
  cp -R "$APP" "$HOME/Applications/"
  echo "→ installed to ~/Applications/Hand Control.app"
fi
echo "✓ built $APP"
