#!/bin/bash
# Runs Crew's poller (poller.mjs) in the foreground, to debug: it normally runs as a launchd agent
# (./service.sh). One per inbox.db: it refuses while another one is alive.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)

security find-generic-password -s crew -w >/dev/null 2>&1 || {
  echo "Missing Notion token: security add-generic-password -s crew -a notion -w <ntn_...>" >&2
  exit 1
}
NODE_NO_WARNINGS=1 exec node "$HERE/poller.mjs"
