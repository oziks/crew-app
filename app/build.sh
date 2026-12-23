#!/bin/bash
# Builds the Spotlight panel into ~/Applications/Crew Panel.app and restarts it if it runs under launchd, and Crew
# into ~/Applications/Crew.app (a regular app: open it from Spotlight or the Dock).
# Usage: ./build.sh [install|uninstall]: install also starts it at login (launchd agent), uninstall removes that.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# The main checkout, even when built from a worktree: a worktree goes away, the apps would lose the inbox with it.
REPO=$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")
APP="$HOME/Applications/Crew Panel.app"
LABEL=local.crew.panel
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN="$APP/Contents/MacOS/CrewPanel"

if [ "${1:-}" = uninstall ]; then
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  exit
fi

swift build -c release --package-path "$HERE"
rm -rf "$APP/Contents" # the bundle itself stays: deleting it drops it from Spotlight until a reindex
mkdir -p "$APP/Contents/MacOS"
cp "$HERE/.build/release/CrewPanel" "$BIN"
# One version for the repo, the git tag and the app: package.json's.
VERSION=$(jq -r .version "$HERE/../package.json")
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>Crew Panel</string>
  <key>CFBundleExecutable</key><string>CrewPanel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>CrewRepo</key><string>$REPO</string>
</dict></plist>
PLIST
codesign --force -s - "$APP"

# Crew, the main app; it answers the panel's crew:// links.
CREW="$HOME/Applications/Crew.app"
rm -rf "$CREW/Contents"
mkdir -p "$CREW/Contents/MacOS" "$CREW/Contents/Resources"
cp "$HERE/.build/release/CrewApp" "$CREW/Contents/MacOS/CrewApp"
# The icon: Resources/AppIcon.png (square, transparent around its own shape) in every size macOS asks for.
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$HERE/Resources/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$HERE/Resources/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$CREW/Contents/Resources/AppIcon.icns"
cp "$HERE/Resources/CrewAvatar.png" "$CREW/Contents/Resources/" # Crew's face where it speaks itself
cp "$HERE/Resources/MenuBarIcon.png" "$HERE/Resources/MenuBarIcon@2x.png" "$CREW/Contents/Resources/" # the crow in the menu bar
cat >"$CREW/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.crew.app</string>
  <key>CFBundleName</key><string>Crew</string>
  <key>CFBundleExecutable</key><string>CrewApp</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>local.crew.app</string>
    <key>CFBundleURLSchemes</key><array><string>crew</string></array>
  </dict></array>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>NSAppleEventsUsageDescription</key><string>Crew opens GitHub and Notion in the same Chrome tab every time.</string>
  <key>CrewRepo</key><string>$REPO</string>
</dict></plist>
PLIST
# macOS asks for the Chrome permission in the Mac's language: the French text beside the English one of Info.plist.
mkdir -p "$CREW/Contents/Resources/fr.lproj"
cat >"$CREW/Contents/Resources/fr.lproj/InfoPlist.strings" <<'STRINGS'
"NSAppleEventsUsageDescription" = "Crew ouvre GitHub et Notion dans le même onglet de Chrome à chaque fois.";
STRINGS
codesign --force -s - "$CREW"
touch "$CREW" # a new date: macOS reads the icon again (Dock, notifications) instead of its cached one
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$CREW"

if [ "${1:-}" = install ]; then
  cat >"$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict></plist>
PLIST
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  # bootout returns before the service is gone, and bootstrap fails (5: Input/output error) while it is still there.
  for _ in $(seq 50); do launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1 || break; sleep 0.1; done
  launchctl bootstrap "gui/$UID" "$PLIST"
elif launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; then
  launchctl kickstart -k "gui/$UID/$LABEL"
fi
echo "$APP"
echo "$CREW"
