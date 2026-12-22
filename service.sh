#!/bin/bash
# The poller as a launchd agent: starts at login, restarts if it stops, logs to ~/.notion-inbox/poller.log.
# Usage: ./service.sh install|uninstall|status|logs
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
LABEL=local.notion-inbox.poller
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/.notion-inbox/poller.log"
DOMAIN="gui/$(id -u)"

case "${1:-status}" in
  install)
    security find-generic-password -s notion-inbox -w >/dev/null 2>&1 || {
      echo "Missing Notion token: security add-generic-password -s notion-inbox -a notion -w <ntn_...>" >&2
      exit 1
    }
    node=$(command -v node) # launchd has no nvm PATH: pin the node found now (rerun install after a node upgrade)
    mkdir -p "$(dirname "$PLIST")" "$(dirname "$LOG")"
    cat >"$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$node</string><string>$HERE/poller.mjs</string></array>
  <key>WorkingDirectory</key><string>$HERE</string>
  <key>EnvironmentVariables</key><dict><key>NODE_NO_WARNINGS</key><string>1</string></dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    launchctl bootstrap "$DOMAIN" "$PLIST"
    echo "Installed $LABEL (node $node). Logs: $LOG"
    ;;
  uninstall)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "Removed $LABEL"
    ;;
  status)
    launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -E '^\s+(state|pid|last exit code) =' || echo "$LABEL not installed"
    db="${NOTION_INBOX_DB:-$HOME/.notion-inbox/inbox.db}"
    echo "last poll: $(sqlite3 "$db" "SELECT datetime(v, 'localtime') FROM meta WHERE k = 'last_poll'" 2>/dev/null)"
    ;;
  logs) tail -n 50 -f "$LOG" ;;
  *) echo "Usage: $0 install|uninstall|status|logs" >&2; exit 1 ;;
esac
