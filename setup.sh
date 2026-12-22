#!/bin/bash
# Installs Crew on this Mac, step by step; safe to run again (each step skips what is already there).
#   1. checks the tools it needs; 2. stores the Notion integration's token in the Keychain; 3. asks who you are and what
#   to watch (bin/setup.mjs → ~/.notion-inbox/config.json); 4. installs the Node dependencies; 5. builds the apps into
#   ~/Applications; 6. starts the poller and the engine at login (launchd); 7. registers the inbox's MCP server with
#   Claude Code. Guide: README.md.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
cd "$HERE"

step() { printf '\n\033[1m%s\033[0m\n' "$1"; }
fail() { printf '\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

step "1/7 Tools"
[ "$(uname)" = Darwin ] || fail "Crew runs on macOS only."
major=$(sw_vers -productVersion | cut -d. -f1)
[ "$major" -ge 15 ] || fail "macOS 15 or later is needed (this is $(sw_vers -productVersion))."
need() { command -v "$1" >/dev/null || fail "$1 not found: $2"; }
need node "install Node 22.5 or later (https://nodejs.org, or nvm)."
node -e 'const [a,b]=process.versions.node.split(".").map(Number); process.exit(a>22||(a===22&&b>=5)?0:1)' ||
  fail "Node $(node --version) is too old: 22.5 or later is needed (node:sqlite)."
need swift "install Xcode or its command line tools: xcode-select --install"
need git "install Xcode's command line tools: xcode-select --install"
need sqlite3 "it ships with macOS: check your PATH."
need jq "brew install jq (macOS 15 ships it in /usr/bin)."
need gh "brew install gh, then gh auth login (Crew follows your PRs with it)."
need claude "install Claude Code (https://claude.com/claude-code), then run claude once to log in."
gh auth status >/dev/null 2>&1 || fail "gh is not logged in: gh auth login"
echo "ok: macOS $(sw_vers -productVersion), node $(node --version), $(swift --version 2>/dev/null | head -1 | sed 's/.*version \([0-9.]*\).*/swift \1/')"

step "2/7 Notion token"
if security find-generic-password -s notion-inbox -w >/dev/null 2>&1; then
  echo "ok: already in the Keychain (service notion-inbox)."
else
  echo "Create an internal integration at https://www.notion.so/profile/integrations (capabilities: read content,"
  echo "update content, insert content, read comments, insert comments, read user information including email),"
  echo "then share each ticket database with it (••• > Connections)."
  read -r -s -p "Paste its secret (ntn_…): " secret
  echo
  [ -n "$secret" ] || fail "No token given."
  security add-generic-password -U -s notion-inbox -a notion -w "$secret"
  echo "ok: stored in the Keychain."
fi

step "3/7 Dependencies"
npm ci --no-audit --no-fund

step "4/7 Your settings"
NODE_NO_WARNINGS=1 node "$HERE/bin/setup.mjs"

step "5/7 Apps"
"$HERE/app/build.sh" install
echo "ok: ~/Applications/Crew.app and ~/Applications/Inbox Panel.app"

step "6/7 Services"
"$HERE/service.sh" install
"$HERE/engine/service.sh" install

step "7/7 Claude Code"
if claude mcp get notion-inbox >/dev/null 2>&1; then
  echo "ok: the notion-inbox MCP server is already registered."
else
  claude mcp add -s user -e NODE_NO_WARNINGS=1 notion-inbox -- node "$HERE/server.mjs"
  echo "ok: Claude Code sessions can now read your inbox (notion-inbox MCP server)."
fi

printf '\n\033[1mDone.\033[0m Open Crew from Spotlight; the panel opens with ⌥Space. The first poll fills the inbox within a minute.\n'
