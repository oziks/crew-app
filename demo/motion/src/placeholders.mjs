// Local stand-in clips (never committed or published): app screenshots held and crossfaded, with fake cursor, focus
// and keys, so the whole pipeline renders before the real clips exist.
// node src/placeholders.mjs --shots DIR --out DIR
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const args = Object.fromEntries(process.argv.slice(2).reduce((a, v, i, all) => (v.startsWith('--') ? [...a, [v.slice(2), all[i + 1]]] : a), []));
const shots = path.resolve(args.shots);
const out = path.resolve(args.out);
fs.mkdirSync(out, { recursive: true });

const THEME = process.env.DEMO_THEME === 'light' ? 'light' : 'dark';
const SCENES = {
  waiting: [`perf/shots/0-ticket_146-${THEME}.png`, `perf/shots/1-ticket_145-${THEME}.png`],
  search: [`search/shots/2-page_147-${THEME}.png`, `search/shots/3-palette_0-${THEME}.png`, `search/shots/4-palette_add-${THEME}.png`, `search/shots/5-palette_#147-${THEME}.png`],
  fix: [`design-B/shots/0-agent_44-${THEME}.png`, `design-B/shots/2-card_44-${THEME}.png`],
  verify: [`browser/shots/0-agent_140-${THEME}.png`, `login/shots/0-agent_133-${THEME}.png`],
  ci: [`fluid/shots/0-agent_900-${THEME}.png`, `design-B/shots/1-traynext_0-${THEME}.png`],
  pilot: [`perf/shots/2-agent_25-${THEME}.png`, `perf/shots/3-agent_24-${THEME}.png`],
};
const KEYS = { search: [{ t: 1.6, text: '⌘K' }], fix: [{ t: 6.3, text: '⌘↵' }], ci: [{ t: 6.3, text: '⌘↵' }], verify: [{ t: 3.0, text: '⌘⇧B' }] };
const DUR = 9;
const FPS = 60;

const run = (a) =>
  new Promise((res, rej) => {
    const p = spawn('ffmpeg', a, { stdio: ['ignore', 'inherit', 'inherit'] });
    p.on('exit', (c) => (c === 0 ? res() : rej(new Error(`ffmpeg exited ${c}`))));
  });

for (const [name, files] of Object.entries(SCENES)) {
  const n = files.length;
  const seg = DUR / n;
  const fade = 0.35;
  const inputs = files.flatMap((f) => ['-loop', '1', '-t', String(seg + fade), '-i', path.join(shots, f)]);
  let filter = files.map((_, i) => `[${i}:v]scale=2880:1800,fps=${FPS},format=yuv420p,setsar=1[v${i}]`).join(';');
  let last = 'v0';
  for (let i = 1; i < n; i++) {
    filter += `;[${last}][v${i}]xfade=transition=fade:duration=${fade}:offset=${(seg * i).toFixed(3)}[x${i}]`;
    last = `x${i}`;
  }
  await run(['-v', 'error', '-y', ...inputs, '-filter_complex', filter, '-map', `[${last}]`, '-t', String(DUR), '-r', String(FPS),
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '16', '-pix_fmt', 'yuv420p', path.join(out, `${name}.mp4`)]);
  const focus = [
    { t: 1.8, x: 300, y: 220, w: 1500, h: 760, hold: 2.2, label: 'top' },
    { t: 5.4, x: 300, y: 1220, w: 1800, h: 380, hold: 2.4, label: 'card' },
  ];
  const cursor = [];
  const path2 = [[2200, 1500, 0.4], [1100, 600, 1.7], [1100, 600, 2.2], [900, 1500, 5.2], [520, 1505, 6.1], [520, 1505, 6.5], [1400, 900, 8.2]];
  for (let f = 0; f <= DUR * 30; f++) {
    const t = f / 30;
    let i = 0;
    while (i < path2.length - 2 && path2[i + 1][2] <= t) i++;
    const [ax, ay, at] = path2[i];
    const [bx, by, bt] = path2[i + 1];
    const k = Math.min(1, Math.max(0, (t - at) / (bt - at)));
    const e = k * k * (3 - 2 * k);
    cursor.push({ t: +t.toFixed(3), x: Math.round(ax + (bx - ax) * e), y: Math.round(ay + (by - ay) * e), down: (t > 2.25 && t < 2.35) || (t > 6.2 && t < 6.3) });
  }
  fs.writeFileSync(path.join(out, `${name}.json`), JSON.stringify({ width: 2880, height: 1800, fps: FPS, duration: DUR, cursor, focus, keys: KEYS[name] || [] }));
  console.log(name);
}
