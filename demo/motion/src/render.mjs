// Renders a cut to MP4 (parallel chunks, then one concat), or stills for review.
// node src/render.mjs --cut full|30 --clips DIR --out FILE.mp4 [--jobs N] [--poster SECONDS|end --poster-out FILE.png]
// node src/render.mjs --cut full --clips DIR --stills 1.5,12,30 --stills-dir DIR
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildTimeline as build, FPS } from './timeline.mjs';
import { analyze, renderAudio, encodeAudio } from './music.mjs';
import { contactSheet } from './sheet.mjs';
import { Renderer } from './frame.mjs';
import { W, H } from './stage.mjs';

const args = Object.fromEntries(
  process.argv.slice(2).reduce((acc, a, i, all) => (a.startsWith('--') ? [...acc, [a.slice(2), all[i + 1]?.startsWith('--') ? true : all[i + 1] ?? true]] : acc), []),
);
const SELF = fileURLToPath(import.meta.url);
const cut = args.cut || 'full';
const clips = path.resolve(args.clips || 'clips');
// Music (optional): the beat grid locks the edit to bars; without a readable file the cut is silent and unlocked.
const music = typeof args.music === 'string' && fs.existsSync(args.music) ? path.resolve(args.music) : null;
const grid = music ? analyze(music) : null;
const buildTimeline = (c, dir) => build(c, dir, { grid });
const run = (cmd, a) =>
  new Promise((res, rej) => {
    const p = spawn(cmd, a, { stdio: ['ignore', 'inherit', 'inherit'] });
    p.on('exit', (c) => (c === 0 ? res() : rej(new Error(`${cmd} exited ${c}`))));
  });

const X264 = ['-c:v', 'libx264', '-preset', 'slow', '-crf', '13', '-pix_fmt', 'yuv420p', '-profile:v', 'high',
  '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-x264-params', 'keyint=120:min-keyint=1'];

async function chunk(a, b, seg) {
  const tl = buildTimeline(cut, clips);
  const r = new Renderer(tl);
  await r.init();
  const enc = spawn('ffmpeg', ['-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', `${W}x${H}`, '-r', String(FPS), '-i', '-',
    '-vf', 'scale=out_color_matrix=bt709:out_range=tv', ...X264, seg], { stdio: ['pipe', 'inherit', 'inherit'] });
  const done = new Promise((res, rej) => enc.on('exit', (c) => (c === 0 ? res() : rej(new Error(`encoder exited ${c}`)))));
  for (let f = a; f < b; f++) {
    const canvas = await r.render(f);
    const px = canvas.getContext('2d').getImageData(0, 0, W, H).data;
    if (!enc.stdin.write(Buffer.from(px.buffer, px.byteOffset, px.byteLength))) await new Promise((res) => enc.stdin.once('drain', res));
    if (process.send && (f - a) % 30 === 0) process.send({ done: f - a });
  }
  enc.stdin.end();
  await done;
  r.close();
}

async function stills() {
  const tl = buildTimeline(cut, clips);
  const r = new Renderer(tl);
  await r.init();
  const dir = path.resolve(args['stills-dir'] || 'stills');
  fs.mkdirSync(dir, { recursive: true });
  for (const s of String(args.stills).split(',')) {
    const f = Math.min(tl.frames - 1, Math.round(Number(s) * FPS));
    const canvas = await r.render(f);
    const file = path.join(dir, `${cut}-${String(f).padStart(5, '0')}.png`);
    fs.writeFileSync(file, canvas.toBuffer('image/png'));
    console.log(file);
  }
  r.close();
}

async function main() {
  const tl = buildTimeline(cut, clips);
  const out = path.resolve(args.out || `out/crew-demo${cut === 'full' ? '' : `-${cut}s`}.mp4`);
  fs.mkdirSync(path.dirname(out), { recursive: true });
  const jobs = Number(args.jobs) || Math.max(2, Math.min(12, os.cpus().length - 4));
  const work = fs.mkdtempSync(path.join(path.dirname(out), '.work-'));
  console.log(`${cut}: ${tl.total.toFixed(2)} s, ${tl.frames} frames, ${jobs} jobs`);
  for (const s of tl.scenes) console.log(`  ${s.kind.padEnd(7)} ${(s.name || '').padEnd(8)} ${s.start.toFixed(2).padStart(6)} +${s.dur.toFixed(2)}`);
  const size = Math.ceil(tl.frames / jobs);
  const segs = [];
  let progress = 0;
  const started = Date.now();
  await Promise.all(
    Array.from({ length: jobs }, (_, j) => {
      const a = j * size;
      const b = Math.min(tl.frames, a + size);
      if (a >= b) return null;
      const seg = path.join(work, `seg-${String(j).padStart(3, '0')}.mp4`);
      segs.push(seg);
      return new Promise((res, rej) => {
        const p = spawn(process.execPath, [SELF, '--cut', cut, '--clips', clips, ...(music ? ['--music', music] : []), '--chunk', `${a}:${b}`, '--seg', seg], { stdio: ['ignore', 'inherit', 'inherit', 'ipc'] });
        let last = 0;
        p.on('message', (m) => {
          progress += m.done - last;
          last = m.done;
          process.stdout.write(`\r  ${Math.round((100 * progress) / tl.frames)}%  ${((Date.now() - started) / 1000).toFixed(0)} s `);
        });
        p.on('exit', (c) => (c === 0 ? res() : rej(new Error(`chunk ${a}:${b} exited ${c}`))));
      });
    }),
  );
  segs.sort();
  const list = path.join(work, 'list.txt');
  fs.writeFileSync(list, segs.map((s) => `file '${s}'`).join('\n'));
  // One concat, then the music edit (or a silent stereo track as the slot for one).
  if (tl.music) {
    const wav = path.join(work, 'music.wav');
    const m4a = path.join(work, 'music.m4a');
    const edit = renderAudio(tl.music, music, wav);
    const loud = encodeAudio(wav, m4a);
    console.log(`\n  music: ${grid.bpm} BPM, bar ${grid.barLen.toFixed(4)} s, segments ${edit.segments.map(([a, b]) => `${a.toFixed(2)}-${b.toFixed(2)}`).join(' + ')} s, input ${loud.input_i} LUFS`);
    await run('ffmpeg', ['-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', list, '-i', m4a, '-map', '0:v', '-map', '1:a', '-c', 'copy', '-movflags', '+faststart', out]);
    if (args.sheet) await contactSheet(out, wav, tl, path.resolve(args.sheet));
  } else {
    await run('ffmpeg', ['-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', list, '-f', 'lavfi', '-i', 'anullsrc=r=48000:cl=stereo',
      '-map', '0:v', '-map', '1:a', '-c:v', 'copy', '-c:a', 'aac', '-b:a', '128k', '-shortest', '-movflags', '+faststart', out]);
  }
  fs.rmSync(work, { recursive: true, force: true });
  console.log(`\n${out}`);
  if (args.poster) {
    const r = new Renderer(tl);
    await r.init();
    const at = args.poster === 'end' ? tl.frames - 1 : Math.round(Number(args.poster) * FPS);
    const canvas = await r.render(Math.min(tl.frames - 1, at));
    fs.writeFileSync(path.resolve(args['poster-out']), canvas.toBuffer('image/png'));
    r.close();
    console.log(path.resolve(args['poster-out']));
  }
}

if (args.chunk) {
  const [a, b] = String(args.chunk).split(':').map(Number);
  await chunk(a, b, args.seg);
} else if (args.stills) {
  await stills();
} else {
  await main();
}
