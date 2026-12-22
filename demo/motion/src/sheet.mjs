// A listening proxy: the cut's waveform with its beat and bar grid, scene cuts, camera moves and key pops on it,
// two zoomed insets (the hit when the window opens, the jump to the tail) and a frame at every scene cut.
import { createCanvas, loadImage } from '@napi-rs/canvas';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { registerFonts } from './stage.mjs';

function readWav(file) {
  const b = fs.readFileSync(file);
  const data = new Float32Array(b.buffer.slice(b.byteOffset + 44, b.byteOffset + b.length));
  return { data, sr: b.readUInt32LE(24) };
}

function wave(g, wav, x, y, w, h, t0, t1, color) {
  const { data, sr } = wav;
  g.fillStyle = color;
  for (let px = 0; px < w; px++) {
    const a = Math.max(0, Math.floor((t0 + ((t1 - t0) * px) / w) * sr));
    const b = Math.min(data.length / 2, Math.floor((t0 + ((t1 - t0) * (px + 1)) / w) * sr));
    let lo = 0;
    let hi = 0;
    for (let i = a; i < b; i++) {
      const v = (data[i * 2] + data[i * 2 + 1]) / 2;
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    g.fillRect(x + px, y + h / 2 - hi * h * 0.48, 1, Math.max(1, (hi - lo) * h * 0.48));
  }
}

export async function contactSheet(video, wavFile, tl, out) {
  registerFonts();
  const wav = readWav(wavFile);
  const { bar } = tl.music;
  const beat = bar / 4;
  const W = 2400;
  const apps = tl.scenes.filter((s) => s.kind === 'app');
  const cuts = [
    { t: tl.scenes[1].start, label: 'install' },
    ...apps.map((s, i) => ({ t: s.start, label: i === 0 ? `${s.name} (window opens)` : s.name })),
    { t: tl.scenes[tl.scenes.length - 1].start, label: 'outro (tail)' },
  ];
  const moves = apps.flatMap((s) => s.focus?.flatMap((f) => [s.start + f.t0 - 0.32, s.start + f.t1 - 0.32]) ?? []);
  const pops = apps.flatMap((s) => [...s.keys.map((k) => s.start + k.t), ...(s.clicks || []).map((c) => s.start + c.t)]);
  const thumbW = 300;
  const cols = Math.floor((W - 40) / (thumbW + 12));
  const rows = Math.ceil(cuts.length / cols);
  const H = 120 + 300 + 60 + 260 + 40 + rows * (thumbW * 0.625 + 70) + 20;
  const c = createCanvas(W, H);
  const g = c.getContext('2d');
  g.fillStyle = '#0f1013';
  g.fillRect(0, 0, W, H);
  g.fillStyle = '#edeef0';
  g.font = '600 30px Inter';
  g.fillText(`${tl.cut} cut: ${tl.total.toFixed(2)} s, ${tl.music.grid.bpm} BPM, bar ${bar.toFixed(4)} s`, 20, 46);
  g.font = '400 20px Inter';
  g.fillStyle = '#a0a4ab';
  g.fillText('grey: bars, faint: beats, blue: scene cuts, amber: camera move starts, green: key pops and clicks, shaded: crossfade', 20, 82);

  // Full waveform.
  const x0 = 20;
  const ww = W - 40;
  const y0 = 120;
  const wh = 300;
  const X = (t) => x0 + (t / tl.total) * ww;
  for (let t = 0; t <= tl.total + 1e-6; t += beat) {
    const isBar = Math.abs(t / bar - Math.round(t / bar)) < 1e-6;
    g.fillStyle = isBar ? 'rgba(255,255,255,0.16)' : 'rgba(255,255,255,0.05)';
    g.fillRect(Math.round(X(t)), y0, 1, wh);
  }
  g.fillStyle = 'rgba(43,98,238,0.18)';
  g.fillRect(X(tl.music.jumpAt - bar), y0, X(tl.music.jumpAt) - X(tl.music.jumpAt - bar), wh);
  wave(g, wav, x0, y0, ww, wh, 0, tl.total, '#c4c7cd');
  for (const m of moves) {
    g.fillStyle = '#f5c04a';
    g.fillRect(Math.round(X(m)), y0 + wh - 40, 2, 40);
  }
  for (const p of pops) {
    g.fillStyle = '#4cc38a';
    g.fillRect(Math.round(X(p)), y0, 2, 30);
  }
  g.font = '500 16px Inter';
  for (const k of cuts) {
    g.fillStyle = '#2b62ee';
    g.fillRect(Math.round(X(k.t)) - 1, y0 - 6, 3, wh + 12);
  }

  // Insets: the hit and the jump, with the beat grid.
  const inset = (t, label, ix) => {
    const iy = y0 + wh + 60;
    const iw = ww / 2 - 10;
    const span = 2 * bar;
    const T = (s) => ix + ((s - (t - span)) / (2 * span)) * iw;
    for (let s = Math.ceil((t - span) / beat) * beat; s <= t + span; s += beat) {
      const isBar = Math.abs(s / bar - Math.round(s / bar)) < 1e-6;
      g.fillStyle = isBar ? 'rgba(255,255,255,0.3)' : 'rgba(255,255,255,0.1)';
      g.fillRect(Math.round(T(s)), iy, 1, 260);
    }
    wave(g, wav, ix, iy, iw, 260, t - span, t + span, '#c4c7cd');
    g.fillStyle = '#2b62ee';
    g.fillRect(Math.round(T(t)) - 1, iy - 6, 3, 272);
    g.fillStyle = '#edeef0';
    g.font = '500 20px Inter';
    g.fillText(label, ix, iy - 14);
  };
  inset(apps[0].start, `window opens at ${apps[0].start.toFixed(3)} s: track ${(tl.music.start + apps[0].start).toFixed(2)} s (downbeat)`, x0);
  inset(tl.music.jumpAt, tl.music.tail != null ? `outro at ${tl.music.jumpAt.toFixed(3)} s: tail ${tl.music.tail.toFixed(2)} s after a 1 bar crossfade`
    : `outro at ${tl.music.jumpAt.toFixed(3)} s: track ${(tl.music.start + tl.music.jumpAt - (tl.music.loop?.back ?? 0)).toFixed(2)} s, played through${tl.music.loop ? `, one loop back at ${tl.music.loop.at.toFixed(2)} s` : ""}`, x0 + ww / 2 + 10);

  // Frames at every cut, each with its distance to the nearest bar line.
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'crew-sheet-'));
  const ty = y0 + wh + 60 + 260 + 40;
  for (let i = 0; i < cuts.length; i++) {
    const k = cuts[i];
    const f = path.join(tmp, `${i}.png`);
    spawnSync('ffmpeg', ['-v', 'error', '-y', '-ss', (k.t + 0.35).toFixed(3), '-i', video, '-frames:v', '1', '-vf', `scale=${thumbW}:-1`, f]);
    const col = i % cols;
    const row = Math.floor(i / cols);
    const x = x0 + col * (thumbW + 12);
    const y = ty + row * (thumbW * 0.625 + 70);
    if (fs.existsSync(f)) g.drawImage(await loadImage(f), x, y, thumbW, thumbW * 0.5625);
    const off = (k.t - Math.round(k.t / bar) * bar) * 1000;
    g.fillStyle = '#edeef0';
    g.font = '500 17px Inter';
    g.fillText(k.label, x, y + thumbW * 0.5625 + 22);
    g.fillStyle = '#a0a4ab';
    g.fillText(`${k.t.toFixed(3)} s, bar ${Math.round(k.t / bar)}, ${off >= 0 ? '+' : ''}${off.toFixed(1)} ms`, x, y + thumbW * 0.5625 + 44);
  }
  fs.rmSync(tmp, { recursive: true, force: true });
  fs.writeFileSync(out, c.toBuffer('image/png'));
  console.log(out);
}
