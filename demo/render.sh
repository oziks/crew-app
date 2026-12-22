#!/usr/bin/env bash
# Renders the Crew presentation video from the app clips:
#   demo/out/crew-demo.mp4 (about 144 s), demo/out/crew-demo-30s.mp4, demo/out/crew-demo-poster.png
# DEMO_CLIPS: folder of <scene>.mp4 + <scene>.json (default demo/clips). DEMO_OUT: output folder (default demo/out).
# DEMO_COPY: also copy the finals there. PLACEHOLDERS=<screenshots dir>: render from local stand-in clips instead.
# DEMO_MUSIC: the soundtrack (default ~/Downloads/EscapeVelocity.mp3), one with a profile in motion/src/timeline.mjs
# (TRACKS); when missing the cuts are silent. DEMO_TAG: a suffix for the file names (crew-demo-indev.mp4: DEMO_TAG=-indev).
# DEMO_THEME: dark (default) or light.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
CLIPS=${DEMO_CLIPS:-$HERE/clips}
OUT=${DEMO_OUT:-$HERE/out}
MOTION=$HERE/motion
MUSIC=${DEMO_MUSIC:-$HOME/Downloads/EscapeVelocity.mp3}
TAG=${DEMO_TAG:-}
[ -f "$MUSIC" ] || { echo "no music at $MUSIC: rendering silent cuts" >&2; MUSIC=; }

[ -d "$MOTION/node_modules" ] || (cd "$MOTION" && npm ci --no-audit --no-fund)

if [ -n "${PLACEHOLDERS:-}" ]; then
  CLIPS=$OUT/placeholder-clips
  node "$MOTION/src/placeholders.mjs" --shots "$PLACEHOLDERS" --out "$CLIPS"
fi

for scene in waiting sync search fix verify ci pilot; do
  [ -f "$CLIPS/$scene.mp4" ] && [ -f "$CLIPS/$scene.json" ] || { echo "missing $CLIPS/$scene.{mp4,json}" >&2; exit 1; }
done

mkdir -p "$OUT"
node "$MOTION/src/render.mjs" --cut full --clips "$CLIPS" ${MUSIC:+--music "$MUSIC" --sheet "$OUT/crew-demo$TAG-beats.png"} --out "$OUT/crew-demo$TAG.mp4" --poster end --poster-out "$OUT/crew-demo$TAG-poster.png"
node "$MOTION/src/render.mjs" --cut 30 --clips "$CLIPS" ${MUSIC:+--music "$MUSIC" --sheet "$OUT/crew-demo$TAG-30s-beats.png"} --out "$OUT/crew-demo$TAG-30s.mp4"

if [ -n "${DEMO_COPY:-}" ]; then
  mkdir -p "$DEMO_COPY"
  cp "$OUT/crew-demo$TAG.mp4" "$OUT/crew-demo$TAG-30s.mp4" "$OUT/crew-demo$TAG-poster.png" "$DEMO_COPY/"
fi
