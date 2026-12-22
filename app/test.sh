#!/bin/bash
# Runs the panel's logic checks (InboxCore), then nothing else: the UI is checked with InboxPanel --selftest.
set -euo pipefail
cd "$(dirname "$0")"
swift run -q checks
