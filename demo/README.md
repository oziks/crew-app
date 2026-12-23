# Crew product demo

Two steps: `demo/shoot.sh` films the raw clips, `demo/render.sh` edits them into the presentation video.


Crew filming itself, on a fictional inbox (Tidy, a team notes app), with scripted agents. Nothing here reads the real
inbox, Notion, GitHub or Anthropic: everything runs on localhost.

## Shoot

```sh
demo/shoot.sh                 # every scene
demo/shoot.sh fix verify      # some scenes
DEMO_CLIPS=/path/to/clips demo/shoot.sh   # clips elsewhere (default demo/clips/)
DEMO_LANG=en demo/shoot.sh    # in English: the app, the agents and Tidy's content (default fr)
```

Each scene gets its own settings file, `<work>/<scene>/config.json` (`CREW_CONFIG`, for the engine and the app): Alex
on the demo repo (`main`), `language` and `aiLanguage` from `DEMO_LANG`. The user's own config is never read.

For each scene, `shoot.sh` builds a fresh inbox (`fixtures/make.mjs`), starts a demo engine on port 47913
(`DEMO_PORT`), runs `InboxIDE --demo <scene> --dark` (`DEMO_LOOK=light` for the light look), then encodes the clip.
Scratch files go to `demo/out/<scene>/` (`DEMO_WORK`): the inbox, the engine and app logs, the raw `.mov`.

Out, in `DEMO_CLIPS`:

- `<scene>.mp4`: the window only, 2880x1800, 60 fps constant, H.264 crf 14, yuv420p, a still of ~0.5 s at each end.
- `<scene>.json`: `{width, height, fps, duration, cursor: [{t, x, y, down}], focus: [{t, x, y, w, h, hold, label}],
  keys: [{t, text}], marks: [{t, name, x, y, w, h}]}`, pixels of the clip, origin top-left. `cursor` every 1/60 s along
  eased paths (the pointer is synthetic: the compositor draws it), `focus` the rect worth zooming into, `keys` the
  shortcuts pressed, `marks` named targets the Notion and GitHub cards point at (a PR cell, a column header).
- `READY`: the scenes and their durations, written last.

| Scene | What happens |
|---|---|
| `waiting` | T'attend with its reasons, the pointer over two rows, then the Crew pill and the day's brief |
| `sync` | #468 merges on GitHub: its row lands in « Mergées, à clore », Notion's status follows (In review → Ready for prod); rather than closing it, Alex asks today's assistant for a reminder tomorrow 10:00, applies its card; the next morning (the engine's own reminder tick on a clock moved forward, `jumpTo`) #106 is back under Rappels |
| `search` | ⌘K, "export" typed, grouped results with bold matches, ↵ opens #104 |
| `fix` | #104's page, "Corriger", one line of context typed, ⌘↵: the fix agent reads the Notion page and the code, names the cause, edits, tests, ends on Fait / En cours / Suite |
| `verify` | the "Vérifier dans le navigateur" card of #107 applied: browser steps and screenshots inline |
| `ci` | #479's CI goes red, Crew tells the agent, it isolates the test and proposes "Corriger la CI", applied: push, green, then tidy-bot's review answered until approved |
| `pilot` | a filter on the Export tickets, ⇧⌘D, a one line intent: the pilot reads the queue, the 5 Notion pages and the code, proposes waves, "Go." launches wave 1; #111's agent checks its PDF against the Export v2 maquette, wave 2 follows |

## How it works

- `fixtures/make.mjs <dir>`: the inbox with the engine's own schema (`openDb` from `notion.mjs`), ~25 tickets, agents
  with their transcripts, PRs on `tidy/app`, reminders, a learnt `git push` rule; a git repo with a local bare
  `origin` for the worktrees; Tidy's screens (`fixtures/shots.mjs`, headless Chrome on inline HTML).
- `fixtures/script.mjs`: what each agent says and does, step by step (text, tool calls and results, screenshots,
  cards through the real `mcp__crew__propose`, the pilot's real tools), plus GitHub's answers and the `ci-red` trigger.
- `ENGINE_DEMO=<script.json>` (`engine/demo.mjs`): the engine runs unchanged except for the model, replaced by the
  scripted `query`, GitHub, read by the real PR watch from the script, and Notion, a page change stored by the
  poller's own functions (`notionChange`). `POST /demo/<trigger>` plays a trigger.
- `InboxIDE --demo <scene>` (`app/Sources/InboxIDE/Demo.swift`): its own defaults suite (`local.notion-inbox.ide2.demo`),
  events posted to its own window only (never global, never the real mouse), and `DemoRecorder` filming the window:
  the window server's image of this app's own window (no screen permission needed), else AppKit's `cacheDisplay`
  (`DEMO_CAPTURE=views`). Frames keep the time they were drawn; ffmpeg resamples to 60 fps.

## Edit: the presentation video

`demo/render.sh` renders the two cuts from the app clips:

- `demo/out/crew-demo.mp4` (about 144 s: install, waiting, sync, fix, verify, ci, pilot) and
  `demo/out/crew-demo-30s.mp4` (install, sync, fix, ci), H.264 1080p60 with AAC 256k audio
- `demo/out/crew-demo-poster.png`, and with music `crew-demo-beats.png` / `crew-demo-30s-beats.png`: the waveform with
  the beat grid, scene cuts and camera moves on it, to check the edit lands on the music

Inputs, all through the environment:

- `DEMO_CLIPS`: folder of `<scene>.mp4` + `<scene>.json` for `waiting sync search fix verify ci pilot` (default `demo/clips/`)
- `DEMO_MUSIC`: the soundtrack (default `~/Downloads/EscapeVelocity.mp3`), one with a profile in `TRACKS`
  (`src/timeline.mjs`): Escape Velocity or `sb_indevelopment.mp3`; never committed
- `DEMO_TAG`: a suffix for the file names, e.g. `DEMO_TAG=-indev` gives `crew-demo-indev.mp4`
- `DEMO_OUT`, `DEMO_COPY`, `DEMO_THEME` (`dark` or `light`), `PLACEHOLDERS` (local stand-in clips from screenshots)

The compositor is `demo/motion` (Node, `@napi-rs/canvas`, ffmpeg). With music, the beat grid is detected from the
track (`node demo/motion/src/music.mjs <file>` prints it) and each track's profile says where the window opens and
how the outro lands: Escape Velocity opens in its steady body and jumps to its tail with a one bar equal power
crossfade; In Development plays through, looping back once in its steady body when the cut is longer than the
track, the outro on its own descent. Every scene starts on a bar line. Paced for
reading: only the clips' dead stretches (an agent's tool lines scrolling, marked by `Demo.idle`) may play faster, 2x
at most; each scene's payoff holds about 3 s, camera moves take about a bar. Mix: two pass loudnorm to -16 LUFS, -1 dBTP.

Notion and GitHub (`src/integrations.mjs`): one at a time, 2 bars each from a bar line, small callouts with the apps' marks name the PR and Notion
columns, and drawn cards (a Notion page with its Status, a GitHub PR with its checks and tidy-bot's review) slide in
beside the window with a line to the row, cell or panel they feed. Stylized, fictional, the marks from the app's own
badges (Simple Icons, CC0).

### Credits

Musique : "Escape Velocity", Scott Buckley (www.scottbuckley.com.au), licence CC BY 4.0
(https://creativecommons.org/licenses/by/4.0/). The video's outro carries the same credit.

Musique (version `-indev`) : "In Development", Scott Buckley (www.scottbuckley.com.au), licence CC BY 4.0. The outro of
that version carries its credit.

Fonts: Inter and JetBrains Mono (SIL Open Font License).
