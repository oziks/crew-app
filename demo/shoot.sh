#!/bin/bash
# Shoots the demo's raw clips: for each scene, a fresh fictional inbox (fixtures/make.mjs), a demo engine on it
# (ENGINE_DEMO: scripted agents, scripted GitHub), then Crew playing the scene in its own window and filming it.
# Usage: demo/shoot.sh [scene…]   (default: every scene)
#   DEMO_CLIPS: where the clips go (default demo/clips)   DEMO_WORK: scratch (default demo/out)
#   DEMO_PORT: the demo engine's port (default 47913)     DEMO_LOOK: dark (default) or light
#   DEMO_LANG: fr (default) or en: the app's language, the agents' and the fictional content's
# Writes <clips>/<scene>.mp4 (2880x1800, 60 fps CFR, H.264 crf 14, yuv420p) and <clips>/<scene>.json (pointer, focus,
# keys), then <clips>/READY listing the scenes and their durations.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
CLIPS=${DEMO_CLIPS:-$HERE/clips}
WORK=${DEMO_WORK:-$HERE/out}
PORT=${DEMO_PORT:-47913}
LOOK=${DEMO_LOOK:-dark}
LANG_=${DEMO_LANG:-fr}
case "$LANG_" in fr|en) ;; *) echo "DEMO_LANG: fr or en" >&2; exit 2 ;; esac
export DEMO_LANG=$LANG_
ALL=(waiting sync search fix verify ci pilot)
SCENES=("$@")
[ ${#SCENES[@]} -gt 0 ] || SCENES=("${ALL[@]}")
mkdir -p "$CLIPS" "$WORK"

(cd "$ROOT/app" && swift build -q --product InboxIDE)
APP="$ROOT/app/.build/debug/InboxIDE"

engine_pid=""
stop_engine() { if [ -n "$engine_pid" ]; then kill "$engine_pid" 2>/dev/null || true; wait "$engine_pid" 2>/dev/null || true; engine_pid=""; fi; }
trap stop_engine EXIT

for scene in "${SCENES[@]}"; do
  dir="$WORK/$scene"
  echo "== $scene"
  mkdir -p "$dir"
  # The demo's own settings, never the user's: Alex on the demo repo (created on main), in DEMO_LANG.
  export CREW_CONFIG="$dir/config.json"
  cat >"$CREW_CONFIG" <<JSON
{
  "name": "Alex",
  "language": "$LANG_",
  "aiLanguage": "$LANG_",
  "repo": "$dir/repo",
  "branch": "main",
  "worktrees": "$dir/wt",
  "devUrl": "http://localhost:5173",
  "links": { "github": "https://github.example/tidy/app/pulls", "notion": "https://notion.example/tidy/alex" }
}
JSON
  node --no-warnings "$HERE/fixtures/make.mjs" "$dir" >/dev/null
  rm -f "$dir/engine.json"
  NODE_NO_WARNINGS=1 CREW_USER_NAME=Alex NOTION_INBOX_DB="$dir/inbox.db" NOTION_INBOX_REPO="$dir/repo" NOTION_INBOX_BRANCH=main \
    NOTION_INBOX_WORKTREES="$dir/wt" ENGINE_BROWSER_DIR="$dir/browser" ASSISTANT_CWD="$dir/assistant" ENGINE_PORT="$PORT" \
    ENGINE_CONFIG="$dir/engine.json" ENGINE_DEMO="$dir/script.json" node "$ROOT/engine/server.mjs" >"$dir/engine.log" 2>&1 &
  engine_pid=$!
  for _ in $(seq 50); do [ -s "$dir/engine.json" ] && break; sleep 0.1; done
  [ -s "$dir/engine.json" ] || { echo "engine did not start: $dir/engine.log" >&2; exit 1; }

  CREW_CONFIG="$CREW_CONFIG" CREW_USER_NAME=Alex NOTION_INBOX_DB="$dir/inbox.db" ENGINE_CONFIG="$dir/engine.json" DEMO_OUT="$dir" \
    perl -e 'alarm 180; exec @ARGV' "$APP" --demo "$scene" "--$LOOK" </dev/null 2>"$dir/app.log" || { cat "$dir/app.log" >&2; exit 1; }
  grep '^demo:' "$dir/app.log" || true
  stop_engine

  # Variable frame rate (each frame at the time it was drawn) to a constant 60 fps, held frames repeated.
  ffmpeg -loglevel error -y -i "$dir/$scene.mov" -vf "fps=60,format=yuv420p" -c:v libx264 -preset slow -crf 14 \
    -color_primaries bt709 -color_trc bt709 -colorspace bt709 -movflags +faststart -an "$CLIPS/$scene.mp4"
  cp "$dir/$scene.raw.json" "$CLIPS/$scene.json"
done

# READY: every clip there, with its duration (the compositor polls for this file).
{
  for scene in "${ALL[@]}"; do
    [ -f "$CLIPS/$scene.mp4" ] || continue
    printf '%s\t%s s\t%s\n' "$scene" "$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$CLIPS/$scene.mp4" | xargs printf '%.2f')" "$CLIPS/$scene.mp4"
  done
} >"$CLIPS/READY.tmp" && mv "$CLIPS/READY.tmp" "$CLIPS/READY"
cat "$CLIPS/READY"
