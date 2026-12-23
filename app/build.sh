#!/bin/bash
# Builds the Spotlight panel into ~/Applications/Inbox Panel.app and restarts it if it runs under launchd, and the IDE
# into ~/Applications/Crew.app (a regular app: open it from Spotlight or the Dock).
# Usage: ./build.sh [install|uninstall]: install also starts it at login (launchd agent), uninstall removes that.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
# The main checkout, even when built from a worktree: a worktree goes away, the apps would lose the inbox with it.
REPO=$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")
APP="$HOME/Applications/Inbox Panel.app"
LABEL=local.notion-inbox.panel
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN="$APP/Contents/MacOS/InboxPanel"

if [ "${1:-}" = uninstall ]; then
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  exit
fi

swift build -c release --package-path "$HERE"
rm -rf "$APP/Contents" # the bundle itself stays: deleting it drops it from Spotlight until a reindex
mkdir -p "$APP/Contents/MacOS"
cp "$HERE/.build/release/InboxPanel" "$BIN"
# One version for the repo, the git tag and the app: package.json's.
VERSION=$(jq -r .version "$HERE/../package.json")
cat >"$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>Inbox Panel</string>
  <key>CFBundleExecutable</key><string>InboxPanel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>InboxRepo</key><string>$REPO</string>
</dict></plist>
PLIST
codesign --force -s - "$APP"

# Crew (the IDE): the rail layout (InboxLayout 2) is the only one; it answers the panel's inbox-ide:// links. It keeps
# the bundle id of the "Inbox IDE 2" it was tried as, so its saved tabs and settings carry over.
IDE2="$HOME/Applications/Crew.app"
rm -rf "$IDE2/Contents"
mkdir -p "$IDE2/Contents/MacOS" "$IDE2/Contents/Resources"
cp "$HERE/.build/release/InboxIDE" "$IDE2/Contents/MacOS/InboxIDE"
# The icon: Resources/AppIcon.png (square, transparent around its own shape) in every size macOS asks for.
ICONSET=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$HERE/Resources/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) "$HERE/Resources/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$IDE2/Contents/Resources/AppIcon.icns"
cp "$HERE/Resources/CrewAvatar.png" "$IDE2/Contents/Resources/" # Crew's face where it speaks itself
cp "$HERE/Resources/MenuBarIcon.png" "$HERE/Resources/MenuBarIcon@2x.png" "$IDE2/Contents/Resources/" # the crow in the menu bar
cat >"$IDE2/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.notion-inbox.ide2</string>
  <key>CFBundleName</key><string>Crew</string>
  <key>CFBundleExecutable</key><string>InboxIDE</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array><dict>
    <key>CFBundleURLName</key><string>local.notion-inbox.ide</string>
    <key>CFBundleURLSchemes</key><array><string>inbox-ide</string></array>
  </dict></array>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>NSAppleEventsUsageDescription</key><string>Crew opens GitHub and Notion in the same Chrome tab every time.</string>
  <key>InboxLayout</key><string>2</string>
  <key>InboxRepo</key><string>$REPO</string>
</dict></plist>
PLIST
# macOS asks for the Chrome permission in the Mac's language: the French text beside the English one of Info.plist.
mkdir -p "$IDE2/Contents/Resources/fr.lproj"
cat >"$IDE2/Contents/Resources/fr.lproj/InfoPlist.strings" <<'STRINGS'
"NSAppleEventsUsageDescription" = "Crew ouvre GitHub et Notion dans le même onglet de Chrome à chaque fois.";
STRINGS
# Its former names go once they are closed: a running app is never pulled from under the user.
for OLD in "$HOME/Applications/Inbox IDE 2.app" "$HOME/Applications/Inbox IDE.app"; do
  [ -d "$OLD" ] || continue
  if pgrep -f "$OLD/Contents/MacOS/" >/dev/null; then
    echo "$(basename "$OLD") is still open: quit it, the next build removes it" >&2
  else
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$OLD"
    rm -rf "${OLD:?}"
  fi
done
codesign --force -s - "$IDE2"
touch "$IDE2" # a new date: macOS reads the icon again (Dock, notifications) instead of its cached one
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$IDE2"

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
echo "$IDE2"
