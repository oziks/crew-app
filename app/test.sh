#!/bin/bash
# Runs the panel's logic checks (CrewCore), then nothing else: the UI is checked with CrewPanel --selftest.
set -euo pipefail
cd "$(dirname "$0")"
swift run -q checks
