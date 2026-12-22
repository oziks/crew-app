#!/bin/bash
# The IDE engine as a launchd agent: starts at login, restarts if it stops, logs to ~/.notion-inbox/engine.log.
# Usage: engine/service.sh install|uninstall|status|logs
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
LABEL=local.notion-inbox.engine
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/.notion-inbox/engine.log"
DOMAIN="gui/$(id -u)"

case "${1:-status}" in
  install)
    node=$(command -v node) # launchd has no nvm PATH: pin the node found now (rerun install after a node upgrade)
    # The agents run git, gh, sqlite3, jq and Claude Code's tools: give them the login shell's PATH.
    path=$(/bin/zsh -lic 'printf "%s" "$PATH"' 2>/dev/null | tail -1)
    mkdir -p "$(dirname "$PLIST")" "$(dirname "$LOG")"
    cat >"$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$node</string><string>$HERE/server.mjs</string></array>
  <key>WorkingDirectory</key><string>$(dirname "$HERE")</string>
  <key>EnvironmentVariables</key><dict>
    <key>NODE_NO_WARNINGS</key><string>1</string>
    <key>PATH</key><string>$path</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    # bootout returns before the service is gone, and bootstrap fails (5: Input/output error) while it is still there.
    for _ in $(seq 50); do launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || break; sleep 0.1; done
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
    ;;
  logs) tail -n 50 -f "$LOG" ;;
  *) echo "Usage: $0 install|uninstall|status|logs" >&2; exit 1 ;;
esac
