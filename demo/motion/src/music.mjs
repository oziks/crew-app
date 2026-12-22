// Music: beat and downbeat grid from the track itself (spectral flux onsets, autocorrelation tempo, comb phase fit),
// and the audio edit of a cut (segments joined by equal power crossfades on bar lines).
// node src/music.mjs FILE.mp3   prints the grid and how tight the onsets sit on it.
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const CACHE = path.join(HERE, '..', '.cache');
const SR = 22050;
const HOP = 128;
const WIN = 1024;

export function decode(file, sr = SR, channels = 1) {
  const r = spawnSync('ffmpeg', ['-v', 'error', '-i', file, '-ac', String(channels), '-ar', String(sr), '-f', 'f32le', '-'], { maxBuffer: 1 << 30 });
  if (r.status !== 0) throw new Error(`ffmpeg decode failed: ${r.stderr}`);
  const b = r.stdout;
  return new Float32Array(b.buffer.slice(b.byteOffset, b.byteOffset + b.length));
}

function fft(re, im) {
  const n = re.length;
  for (let i = 1, j = 0; i < n; i++) {
    let bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) {
      [re[i], re[j]] = [re[j], re[i]];
      [im[i], im[j]] = [im[j], im[i]];
    }
  }
  for (let len = 2; len <= n; len <<= 1) {
    const a = (-2 * Math.PI) / len;
    const wr = Math.cos(a);
    const wi = Math.sin(a);
    for (let i = 0; i < n; i += len) {
      let cr = 1;
      let ci = 0;
      for (let k = 0; k < len / 2; k++) {
        const ur = re[i + k];
        const ui = im[i + k];
        const vr = re[i + k + len / 2] * cr - im[i + k + len / 2] * ci;
        const vi = re[i + k + len / 2] * ci + im[i + k + len / 2] * cr;
        re[i + k] = ur + vr;
        im[i + k] = ui + vi;
        re[i + k + len / 2] = ur - vr;
        im[i + k + len / 2] = ui - vi;
        const t = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = t;
      }
    }
  }
}

// Onset strength per hop: half wave rectified log spectral flux, full band and low band (kick, bass) apart.
function onsets(x) {
  const frames = Math.floor((x.length - WIN) / HOP);
  const full = new Float32Array(frames);
  const low = new Float32Array(frames);
  const rms = new Float32Array(frames);
  const hann = Float32Array.from({ length: WIN }, (_, i) => 0.5 - 0.5 * Math.cos((2 * Math.PI * i) / WIN));
  let prev = new Float32Array(WIN / 2);
  const lowBin = Math.round((180 * WIN) / SR);
  const re = new Float64Array(WIN);
  const im = new Float64Array(WIN);
  for (let f = 0; f < frames; f++) {
    let e = 0;
    for (let i = 0; i < WIN; i++) {
      const v = x[f * HOP + i];
      e += v * v;
      re[i] = v * hann[i];
      im[i] = 0;
    }
    rms[f] = Math.sqrt(e / WIN);
    fft(re, im);
    const mag = new Float32Array(WIN / 2);
    let s = 0;
    let sl = 0;
    for (let k = 1; k < WIN / 2; k++) {
      mag[k] = Math.log1p(1000 * Math.hypot(re[k], im[k]));
      const d = mag[k] - prev[k];
      if (d > 0) {
        s += d;
        if (k <= lowBin) sl += d;
      }
    }
    full[f] = s;
    low[f] = sl;
    prev = mag;
  }
  // Remove the slow trend so loud sections do not dominate the comb.
  const detrend = (a) => {
    const out = new Float32Array(a.length);
    const w = Math.round((0.5 * SR) / HOP);
    let acc = 0;
    for (let i = 0; i < a.length; i++) {
      acc += a[i];
      if (i >= 2 * w) acc -= a[i - 2 * w];
      const mean = acc / Math.min(i + 1, 2 * w);
      out[i] = Math.max(0, a[i] - mean);
    }
    return out;
  };
  return { full: detrend(full), low: detrend(low), rms, fps: SR / HOP };
}

// Value of a signal at fractional frame f (linear).
const at = (a, f) => {
  const i = Math.floor(f);
  if (i < 0 || i >= a.length - 1) return 0;
  return a[i] + (a[i + 1] - a[i]) * (f - i);
};

export function analyze(file) {
  const stat = fs.statSync(file);
  const key = `${path.basename(file)}-${stat.size}-${Math.round(stat.mtimeMs)}.json`;
  const cached = path.join(CACHE, key);
  if (fs.existsSync(cached)) return JSON.parse(fs.readFileSync(cached, 'utf8'));
  const x = decode(file);
  const { full, low, rms, fps } = onsets(x);
  const duration = x.length / SR;

  // Tempo: autocorrelation of the onset curve over 70..180 BPM, then a fine comb search around the best lag.
  let best = { score: -1, lag: 0 };
  for (let bpm = 70; bpm <= 180; bpm += 0.25) {
    const lag = (60 / bpm) * fps;
    let s = 0;
    for (let i = 0; i < full.length - 4 * lag; i += 2) s += full[i] * (at(full, i + lag) + 0.5 * at(full, i + 2 * lag) + 0.5 * at(full, i + 4 * lag));
    if (s > best.score) best = { score: s, lag, bpm };
  }
  // Comb fit of period and phase: maximize onset energy on the grid over the whole track.
  const combScore = (period, phase) => {
    let s = 0;
    for (let f = phase; f < full.length; f += period) s += at(full, f) + 0.5 * (at(full, f - 1) + at(full, f + 1));
    return s;
  };
  let fit = { score: -1 };
  for (let p = best.lag * 0.995; p <= best.lag * 1.005; p += best.lag * 0.00005) {
    for (let ph = 0; ph < p; ph += 0.25) {
      const s = combScore(p, ph);
      if (s > fit.score) fit = { score: s, period: p, phase: ph };
    }
  }
  const beat = fit.period / fps;
  const bpm = 60 / beat;
  const center = WIN / 2 / SR; // a frame's time is its window's center
  const first = fit.phase / fps + center;

  // Downbeat: of the four bar phases, the one whose beats carry the most low band (kick, bass) onset energy.
  const barScore = [0, 1, 2, 3].map((o) => {
    let s = 0;
    for (let k = o; first + k * beat < duration; k += 4) s += at(low, (first - center + k * beat) * fps) + 0.6 * at(full, (first - center + k * beat) * fps);
    return s;
  });
  const down = barScore.indexOf(Math.max(...barScore));
  const bar0 = first + down * beat;

  // Tightness: strong onsets (local peaks in the top 15 %) against the nearest grid beat.
  const sorted = Float32Array.from(full).sort();
  const thr = sorted[Math.floor(sorted.length * 0.85)];
  const devs = [];
  for (let f = 2; f < full.length - 2; f++) {
    if (full[f] > thr && full[f] >= full[f - 1] && full[f] >= full[f + 1] && full[f] >= full[f - 2] && full[f] >= full[f + 2]) {
      const t = f / fps + center;
      const k = Math.round((t - first) / beat);
      const d = t - (first + k * beat);
      if (Math.abs(d) < beat * 0.25) devs.push(Math.abs(d));
    }
  }
  devs.sort((a, b) => a - b);
  const q = (p) => (devs.length ? devs[Math.floor(p * (devs.length - 1))] * 1000 : null);
  // Loudness per bar (dB) to find sections.
  const bars = [];
  for (let t = bar0 - Math.ceil(bar0 / (4 * beat)) * 4 * beat; t < duration; t += 4 * beat) {
    if (t < 0) continue;
    const a = Math.floor(t * fps);
    const b = Math.min(rms.length, Math.floor((t + 4 * beat) * fps));
    let e = 0;
    for (let i = a; i < b; i++) e += rms[i] * rms[i];
    bars.push({ t: +t.toFixed(4), db: +(10 * Math.log10(e / Math.max(1, b - a) + 1e-12)).toFixed(1) });
  }
  const grid = { file, duration, bpm: +bpm.toFixed(3), beat, first, bar0, barLen: 4 * beat, barScore, devMs: { p50: q(0.5), p90: q(0.9), n: devs.length }, bars };
  fs.mkdirSync(CACHE, { recursive: true });
  fs.writeFileSync(cached, JSON.stringify(grid));
  return grid;
}

// Grid helpers in track time.
export const barAt = (g, t) => g.bar0 + Math.round((t - g.bar0) / g.barLen) * g.barLen;

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const g = analyze(process.argv[2]);
  const { bars, ...rest } = g;
  console.log(JSON.stringify(rest, null, 1));
  console.log(bars.map((b, i) => `${i}:${b.t.toFixed(2)}:${b.db}`).join('  '));
}

// The audio of a cut: the track from music.start, an equal power crossfade over the bar before jumpAt into the tail,
// a 0.5 s fade in and a fade over the last bar. Writes a 48 kHz stereo float WAV of exactly the video's length.
export function renderAudio(music, file, outWav) {
  const SRO = 48000;
  const x = decode(file, SRO, 2);
  const frames = Math.round(music.end * SRO);
  const out = new Float32Array(frames * 2);
  const src = (t) => Math.round(t * SRO) * 2;
  const xf0 = music.jumpAt - music.bar;
  // A loop back (music.loop: from video time `at`, the track `back` seconds earlier), crossfaded over the bar before.
  const loop = music.loop ?? null;
  const shiftAt = (t) => (loop && t >= loop.at ? loop.back : 0);
  const jump = music.tail !== null && Math.abs(music.start + music.jumpAt - shiftAt(music.jumpAt) - music.tail) > 0.01;
  for (let i = 0; i < frames; i++) {
    const t = i / SRO;
    let gA = 1;
    let gB = 0;
    if (jump && t >= xf0) {
      const p = Math.min(1, (t - xf0) / music.bar);
      gA = Math.cos((p * Math.PI) / 2);
      gB = Math.sin((p * Math.PI) / 2);
    }
    let env = Math.min(1, t / 0.5);
    const lastBar = music.end - music.bar;
    if (t > lastBar) env *= Math.cos((Math.min(1, (t - lastBar) / music.bar) * Math.PI) / 2);
    let gL = 0; // the looped stream, fading in over the bar before the loop
    if (loop && t >= loop.at - music.bar) gL = t >= loop.at ? 1 : Math.sin(((t - loop.at + music.bar) / music.bar) * Math.PI / 2);
    const a0 = src(music.start + t);
    const a1 = loop ? src(music.start + t - loop.back) : 0;
    const b = src(music.tail - music.jumpAt + t);
    for (let c = 0; c < 2; c++) {
      let v = 0;
      const la = gL < 1 && a0 + c < x.length ? x[a0 + c] : 0;
      const lb = gL > 0 && a1 >= 0 && a1 + c < x.length ? x[a1 + c] : 0;
      const gOld = loop && t >= loop.at - music.bar ? Math.cos((Math.min(1, (t - loop.at + music.bar) / music.bar) * Math.PI) / 2) : 1;
      if (gA > 0) v += gA * (gOld * la + gL * lb);
      if (gB > 0 && b + c < x.length && b >= 0) v += gB * x[b + c];
      out[i * 2 + c] = v * env;
    }
  }
  const header = Buffer.alloc(44);
  const bytes = out.length * 4;
  header.write('RIFF', 0);
  header.writeUInt32LE(36 + bytes, 4);
  header.write('WAVEfmt ', 8);
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(3, 20); // IEEE float
  header.writeUInt16LE(2, 22);
  header.writeUInt32LE(SRO, 24);
  header.writeUInt32LE(SRO * 8, 28);
  header.writeUInt16LE(8, 32);
  header.writeUInt16LE(32, 34);
  header.write('data', 36);
  header.writeUInt32LE(bytes, 40);
  fs.writeFileSync(outWav, Buffer.concat([header, Buffer.from(out.buffer)]));
  const segs = loop ? [[music.start, music.start + loop.at], [music.start + loop.at - loop.back - music.bar, music.start + music.jumpAt - loop.back]] : [[music.start, music.start + music.jumpAt]];
  if (jump) segs.push([music.tail - music.bar, music.tail - music.jumpAt + music.end]);
  else segs[segs.length - 1][1] = music.start - (loop?.back ?? 0) + music.end;
  return { jump, segments: segs };
}

// Two pass loudnorm to -16 LUFS, -1 dBTP, AAC 256k: returns the encoded file and the measured input loudness.
export function encodeAudio(wav, outM4a) {
  const target = 'I=-16:TP=-1:LRA=11';
  const r = spawnSync('ffmpeg', ['-hide_banner', '-i', wav, '-af', `loudnorm=${target}:print_format=json`, '-f', 'null', '-'], { encoding: 'utf8', maxBuffer: 1 << 26 });
  const json = JSON.parse(r.stderr.slice(r.stderr.lastIndexOf('{'), r.stderr.lastIndexOf('}') + 1));
  const second = `loudnorm=${target}:measured_I=${json.input_i}:measured_TP=${json.input_tp}:measured_LRA=${json.input_lra}:measured_thresh=${json.input_thresh}:offset=${json.target_offset}:linear=true`;
  const e = spawnSync('ffmpeg', ['-v', 'error', '-y', '-i', wav, '-af', `${second},aresample=48000`, '-c:a', 'aac', '-b:a', '256k', '-ac', '2', outM4a], { encoding: 'utf8' });
  if (e.status !== 0) throw new Error(e.stderr);
  return json;
}
