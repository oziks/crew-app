// The stage: 1920x1080, the floating window's resting rect, the camera, and the shared visual parts
// (background, shadow, cursor, keycaps, captions, perspective tilt).
import { createCanvas, GlobalFonts, loadImage } from '@napi-rs/canvas';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { clamp, lerp, roundRect, rand, spring, easeOutCubic, inv, smooth } from './util.mjs';

export const W = 1920;
export const H = 1080;
export const WIN = { x: 272, y: 138, w: 1376, h: 860 };
export const WIN_R = 15;
export const ACCENT = '#2b62ee'; // Ink.blue in app/Sources/InboxUI/Theme.swift

// Two looks, matching the app's own themes (Ink in Theme.swift); the clips decide: DEMO_THEME=dark (default) or light.
const THEMES = {
  dark: {
    ink: '#edeef0', // Ink.bright
    muted: '#a0a4ab', // Ink.muted
    bgTop: '#15161a',
    bgBottom: '#0a0b0d',
    glowTop: 'rgba(170,185,215,0.10)',
    glowAccent: 'rgba(43,98,238,0.13)',
    glowSide: 'rgba(120,130,150,0.06)',
    grain: 4,
    shadow: '0,0,0',
    shadowDeep: 0.62,
    shadowTight: 0.4,
    winFill: '#151618', // Ink.bg
    rim: 'rgba(255,255,255,0.16)',
    capFace: '#2a2c31',
    capBase: '#111215',
    capRim: 'rgba(255,255,255,0.14)',
    pill: 'rgba(24,25,29,0.92)',
    pillRim: 'rgba(255,255,255,0.12)',
    term: { bg: '#16171a', bar: '#1e1f23', line: 'rgba(255,255,255,0.08)', text: '#d4d6da', dim: '#80848c', muted: '#a0a4ab', prompt: '#86a8ff', green: '#4cc38a', caret: 'rgba(237,238,240,0.8)' },
    dock: { glass: 'rgba(44,46,52,0.62)', rim: 'rgba(255,255,255,0.12)', sep: 'rgba(255,255,255,0.16)', dot: '#d4d6da', tile: ['#3a3d44', '#24262b'], tileDark: ['#0e0f11', '#050506'], glyph: '#c4c7cd', glyphDark: '#e8eaee' },
  },
  light: {
    ink: '#1c2024',
    muted: '#5f636b',
    bgTop: '#f7f8fa',
    bgBottom: '#eceef2',
    glowTop: 'rgba(255,255,255,0.95)',
    glowAccent: 'rgba(43,98,238,0.07)',
    glowSide: 'rgba(120,130,150,0.08)',
    grain: 5,
    shadow: '16,24,48',
    shadowDeep: 0.2,
    shadowTight: 0.1,
    winFill: '#ffffff',
    rim: 'rgba(0,0,0,0.12)',
    capFace: '#ffffff',
    capBase: '#d9dce3',
    capRim: 'rgba(0,0,0,0.08)',
    pill: 'rgba(255,255,255,0.97)',
    pillRim: 'rgba(0,0,0,0.06)',
    term: { bg: '#ffffff', bar: '#f3f4f6', line: 'rgba(0,0,0,0.07)', text: '#1c2024', dim: '#8a8f98', muted: '#5f636b', prompt: ACCENT, green: '#1e7a52', caret: 'rgba(28,32,36,0.75)' },
    dock: { glass: 'rgba(255,255,255,0.72)', rim: 'rgba(0,0,0,0.08)', sep: 'rgba(0,0,0,0.14)', dot: '#3b3f46', tile: ['#ffffff', '#e6e8ec'], tileDark: ['#3a3d44', '#1e2024'], glyph: '#8b9099', glyphDark: '#e8eaee' },
  },
};
export const T = THEMES[process.env.DEMO_THEME || 'dark'] || THEMES.dark;
export const INK = T.ink;
export const MUTED = T.muted;

const HERE = path.dirname(fileURLToPath(import.meta.url));
const MODS = path.join(HERE, '..', 'node_modules');
const REPO = path.join(HERE, '..', '..', '..');

export function registerFonts() {
  const inter = path.join(MODS, 'inter-ui');
  GlobalFonts.registerFromPath(path.join(inter, 'web', 'Inter-Regular.woff2'), 'Inter');
  GlobalFonts.registerFromPath(path.join(inter, 'web', 'Inter-Medium.woff2'), 'Inter');
  GlobalFonts.registerFromPath(path.join(inter, 'web', 'Inter-SemiBold.woff2'), 'Inter');
  GlobalFonts.registerFromPath(path.join(inter, 'display', 'InterDisplay-SemiBold.woff2'), 'Inter Display');
  GlobalFonts.registerFromPath(path.join(inter, 'display', 'InterDisplay-Bold.woff2'), 'Inter Display');
  GlobalFonts.registerFromPath(path.join(inter, 'display', 'InterDisplay-Medium.woff2'), 'Inter Display');
  const jb = path.join(MODS, '@fontsource', 'jetbrains-mono', 'files');
  GlobalFonts.registerFromPath(path.join(jb, 'jetbrains-mono-latin-400-normal.woff2'), 'JetBrains Mono');
  GlobalFonts.registerFromPath(path.join(jb, 'jetbrains-mono-latin-700-normal.woff2'), 'JetBrains Mono');
}

export const ICON_PATH = path.join(REPO, 'app', 'Resources', 'AppIcon.png');

// ---------- camera ----------

export const OVERVIEW = { x: W / 2, y: H / 2, z: 1 };

// The camera that frames a stage rect (null: the overview), zoom capped at 1.8, never showing past the window edge.
export function cameraFor(r) {
  if (!r) return { ...OVERVIEW };
  const z = clamp(Math.min((W * 0.74) / r.w, (H * 0.7) / r.h), 1, 1.8);
  let x = r.x + r.w / 2;
  let y = r.y + r.h / 2;
  const m = 28;
  const hw = W / (2 * z);
  const hh = H / (2 * z);
  const k = clamp((z - 1) / 0.25); // near 1x the view keeps the overview framing
  x = WIN.w + 2 * m > 2 * hw ? clamp(x, WIN.x - m + hw, WIN.x + WIN.w + m - hw) : lerp(W / 2, WIN.x + WIN.w / 2, k);
  y = WIN.h + 2 * m > 2 * hh ? clamp(y, WIN.y - m + hh, WIN.y + WIN.h + m - hh) : lerp(H / 2, WIN.y + WIN.h / 2, k);
  return { x, y, z };
}

export function applyCamera(ctx, cam) {
  ctx.translate(W / 2, H / 2);
  ctx.scale(cam.z, cam.z);
  ctx.translate(-cam.x, -cam.y);
}

export const toScreen = (cam, x, y) => ({ x: (x - cam.x) * cam.z + W / 2, y: (y - cam.y) * cam.z + H / 2 });

export function clipToStage(clip, x, y) {
  return { x: WIN.x + (x / clip.width) * WIN.w, y: WIN.y + (y / clip.height) * WIN.h };
}

// ---------- precomputed layers ----------

export function makeBackground() {
  const c = createCanvas(W, H);
  const g = c.getContext('2d');
  const base = g.createLinearGradient(0, 0, 0, H);
  base.addColorStop(0, T.bgTop);
  base.addColorStop(1, T.bgBottom);
  g.fillStyle = base;
  g.fillRect(0, 0, W, H);
  const glow = (x, y, r, color) => {
    const rg = g.createRadialGradient(x, y, 0, x, y, r);
    rg.addColorStop(0, color);
    rg.addColorStop(1, color.replace(/[\d.]+\)$/, '0)'));
    g.fillStyle = rg;
    g.fillRect(0, 0, W, H);
  };
  glow(W * 0.5, -120, 1100, T.glowTop);
  glow(W * 0.08, H * 1.05, 900, T.glowAccent);
  glow(W * 0.95, H * 0.85, 800, T.glowSide);
  // Fine grain: breaks gradient banding once encoded.
  const img = g.getImageData(0, 0, W, H);
  const d = img.data;
  for (let i = 0; i < d.length; i += 4) {
    const n = (rand(i) - 0.5) * T.grain;
    d[i] += n;
    d[i + 1] += n;
    d[i + 2] += n;
  }
  g.putImageData(img, 0, 0);
  return c;
}

// A soft two layer shadow for a rounded rect of size w x h, drawn once; pad is the margin around it.
export function makeShadow(w, h, r, { pad = 160, deep = T.shadowDeep, tight = T.shadowTight, dy = 34, blur = 70 } = {}) {
  const c = createCanvas(Math.ceil(w + pad * 2), Math.ceil(h + pad * 2));
  const g = c.getContext('2d');
  g.fillStyle = '#fff';
  const layer = (alpha, b, oy) => {
    g.save();
    g.shadowColor = `rgba(${T.shadow},${alpha})`;
    g.shadowBlur = b;
    g.shadowOffsetY = oy;
    roundRect(g, pad, pad, w, h, r);
    g.fill();
    g.restore();
  };
  layer(deep, blur, dy);
  layer(tight, 10, 3);
  // Punch out the rect: only the shadow is kept, the window paints its own body.
  g.globalCompositeOperation = 'destination-out';
  roundRect(g, pad, pad, w, h, r);
  g.fill();
  return { canvas: c, pad };
}

export async function loadIcon() {
  const img = await loadImage(ICON_PATH);
  const size = img.width;
  const full = createCanvas(size, size);
  full.getContext('2d').drawImage(img, 0, 0);
  // The bird alone: pixels far from the tile's beige, so the intro can assemble tile and bird separately.
  const bird = createCanvas(size, size);
  const bg = bird.getContext('2d');
  bg.drawImage(img, 0, 0);
  const id = bg.getImageData(0, 0, size, size);
  const d = id.data;
  const beige = [239, 213, 187];
  for (let i = 0; i < d.length; i += 4) {
    const dist = Math.hypot(d[i] - beige[0], d[i + 1] - beige[1], d[i + 2] - beige[2]) / 255;
    d[i + 3] = Math.round(d[i + 3] * clamp((dist - 0.12) / 0.18));
  }
  bg.putImageData(id, 0, 0);
  // The tile's bounds inside the 1024 canvas (the PNG is transparent around its own shape).
  return { full, bird, size, tile: { x: 101 / 1024, y: 101 / 1024, w: 823 / 1024, h: 823 / 1024, r: 185 / 1024 }, beige: "#efd5bb" };
}

// ---------- perspective ----------

// Draws src (a canvas) at center cx, cy, size w x h, tilted about its horizontal axis by rx radians (top away when
// positive) with perspective, in horizontal strips. rz rotates in plane.
export function drawTilted(ctx, src, cx, cy, w, h, rx, { rz = 0, alpha = 1, strips = 140, dist = 2.4 } = {}) {
  ctx.save();
  ctx.globalAlpha *= alpha;
  ctx.translate(cx, cy);
  if (rz) ctx.rotate(rz);
  if (Math.abs(rx) < 1e-4) {
    ctx.drawImage(src, -w / 2, -h / 2, w, h);
    ctx.restore();
    return;
  }
  const d = h * dist;
  const proj = (v) => {
    const yr = v * Math.cos(rx);
    const z = -v * Math.sin(rx);
    const s = d / (d + z);
    return { y: yr * s, s };
  };
  const sh = src.height / strips;
  for (let i = 0; i < strips; i++) {
    const v0 = -h / 2 + (h * i) / strips;
    const v1 = -h / 2 + (h * (i + 1)) / strips;
    const a = proj(v0);
    const b = proj(v1);
    const s = (a.s + b.s) / 2;
    ctx.drawImage(src, 0, i * sh, src.width, sh, (-w * s) / 2, a.y, w * s, b.y - a.y + 0.75);
  }
  ctx.restore();
}

// ---------- cursor ----------

const ARROW = [
  [0, 0],
  [0, 21.5],
  [5.2, 16.6],
  [8.6, 24.4],
  [12.2, 22.9],
  [8.9, 15.3],
  [15.6, 15.3],
];

export function drawCursor(ctx, x, y, scale, { alpha = 1, pressed = 0 } = {}) {
  if (alpha <= 0) return;
  ctx.save();
  ctx.globalAlpha *= alpha;
  ctx.translate(x, y);
  const s = scale * (1 - 0.12 * pressed);
  ctx.scale(s, s);
  ctx.translate(-1, -1);
  ctx.beginPath();
  ARROW.forEach(([px, py], i) => (i ? ctx.lineTo(px, py) : ctx.moveTo(px, py)));
  ctx.closePath();
  ctx.shadowColor = 'rgba(0,0,0,0.32)';
  ctx.shadowBlur = 6;
  ctx.shadowOffsetY = 1.5;
  ctx.lineJoin = 'round';
  ctx.lineWidth = 2.6;
  ctx.strokeStyle = '#ffffff';
  ctx.stroke();
  ctx.shadowColor = 'transparent';
  ctx.fillStyle = '#111214';
  ctx.fill();
  ctx.restore();
}

export function drawRipple(ctx, x, y, age, scale) {
  if (age < 0 || age > 0.6) return;
  const k = easeOutCubic(age / 0.6);
  ctx.save();
  ctx.beginPath();
  ctx.arc(x, y, (8 + 30 * k) * scale, 0, Math.PI * 2);
  ctx.fillStyle = `rgba(43,98,238,${0.18 * (1 - k)})`;
  ctx.fill();
  ctx.lineWidth = 2 * scale;
  ctx.strokeStyle = `rgba(43,98,238,${0.55 * (1 - k)})`;
  ctx.stroke();
  ctx.restore();
}

// ---------- keycaps ----------

const MODS_KEYS = new Set(['⌘', '⇧', '⌥', '⌃']);

export function splitKeys(text) {
  const caps = [];
  let rest = '';
  for (const ch of text.replace(/\s*\+\s*/g, '')) {
    if (MODS_KEYS.has(ch) && !rest) caps.push(ch);
    else rest += ch;
  }
  if (rest) caps.push(rest.trim());
  return caps;
}

export function drawKeycaps(ctx, keys, t) {
  // The most recent key event visible at t; each lives 1.5 s.
  const live = keys.filter((k) => t >= k.t - 0.05 && t < k.t + 1.5);
  if (!live.length) return;
  const k = live[live.length - 1];
  const age = t - k.t + 0.05;
  const pop = spring(age, { omega: 18, zeta: 0.62 });
  const out = smooth(inv(1.2, 1.5, t - k.t));
  const alpha = clamp(age / 0.12) * (1 - out);
  const caps = splitKeys(k.text);
  ctx.save();
  ctx.font = '600 30px Inter';
  const h = 62;
  const widths = caps.map((c) => Math.max(h, ctx.measureText(c).width + 36));
  const gap = 10;
  const total = widths.reduce((a, b) => a + b, 0) + gap * (caps.length - 1);
  const cy = 1012 + 10 * (1 - pop) + 8 * out;
  ctx.globalAlpha = alpha;
  ctx.translate(W / 2, cy);
  const sc = 0.86 + 0.14 * pop;
  ctx.scale(sc, sc);
  let x = -total / 2;
  caps.forEach((c, i) => {
    const w = widths[i];
    // A per cap press: each cap dips in turn, like keys pressed in order.
    const press = Math.max(0, 1 - Math.abs(age - 0.1 - i * 0.07) / 0.1);
    const dy = 2.5 * press;
    ctx.save();
    ctx.shadowColor = `rgba(${T.shadow},${T.shadowDeep * 0.9})`;
    ctx.shadowBlur = 18;
    ctx.shadowOffsetY = 6;
    ctx.fillStyle = T.capBase;
    roundRect(ctx, x, -h / 2 + 4, w, h, 14);
    ctx.fill();
    ctx.restore();
    ctx.fillStyle = T.capFace;
    roundRect(ctx, x, -h / 2 + dy, w, h - 4, 14);
    ctx.fill();
    ctx.lineWidth = 1;
    ctx.strokeStyle = T.capRim;
    ctx.stroke();
    ctx.fillStyle = INK;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(c, x + w / 2, dy - 1);
    x += w + gap;
  });
  ctx.restore();
}

// ---------- captions ----------

// A caption whose words rise in one after the other at tIn and leave together at tOut. backing 0..1 puts a soft
// white pill behind it (when the camera zooms and the caption sits over the window).
export const CAPTION_TOP = 72;
export const CAPTION_BOTTOM = 922; // above the keycaps lane

export function drawCaption(ctx, text, t, tIn, tOut, { y = CAPTION_TOP, size = 44, backing = 0, alpha = 1 } = {}) {
  if (!text || t < tIn || t > tOut + 0.5 || alpha <= 0.002) return;
  ctx.save();
  ctx.globalAlpha = alpha;
  const base = alpha;
  ctx.font = `600 ${size}px "Inter Display"`;
  ctx.textBaseline = 'middle';
  const words = text.split(' ');
  const space = ctx.measureText(' ').width;
  const widths = words.map((w) => ctx.measureText(w).width);
  const total = widths.reduce((a, b) => a + b, 0) + space * (words.length - 1);
  const leave = smooth(inv(tOut, tOut + 0.4, t));
  if (backing > 0.01) {
    ctx.save();
    ctx.globalAlpha = base * backing * (1 - leave) * clamp((t - tIn) / 0.3);
    ctx.shadowColor = `rgba(${T.shadow},${T.shadowDeep * 0.8})`;
    ctx.shadowBlur = 30;
    ctx.shadowOffsetY = 8;
    ctx.fillStyle = T.pill;
    roundRect(ctx, W / 2 - total / 2 - 30, y - size * 0.95, total + 60, size * 1.9, size * 0.95);
    ctx.fill();
    ctx.shadowColor = 'transparent';
    ctx.lineWidth = 1;
    ctx.strokeStyle = T.pillRim;
    ctx.stroke();
    ctx.restore();
  }
  let x = W / 2 - total / 2;
  words.forEach((w, i) => {
    const lt = t - tIn - i * 0.045;
    const k = easeOutCubic(clamp(lt / 0.55));
    ctx.globalAlpha = base * k * (1 - leave);
    ctx.fillStyle = INK;
    ctx.fillText(w, x, y + 16 * (1 - k) - 10 * leave);
    x += widths[i] + space;
  });
  ctx.restore();
}
