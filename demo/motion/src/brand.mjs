// Intro and outro: the Crew icon assembling (tile, then the bird gliding in, then a sheen), the wordmark, the tagline.
import { createCanvas } from '@napi-rs/canvas';
import { W, INK, MUTED, drawTilted, makeShadow } from './stage.mjs';
import { clamp, inv, spring, smooth, easeOutCubic, easeInCubic, roundRect, lerp } from './util.mjs';

const ICON_PX = 640; // offscreen resolution of the composed icon

export function makeBrand(icon) {
  const canvas = createCanvas(ICON_PX, ICON_PX);
  const shadow = makeShadow(ICON_PX * 0.5, ICON_PX * 0.5, ICON_PX * 0.5 * icon.tile.r * 1.21, { pad: 120, dy: 30, blur: 60 });
  return { icon, canvas, shadow };
}

// Composes the icon into brand.canvas: tile (0..1), bird (0..1), sheen (0..1, a sweep position).
function composeIcon(brand, tileK, birdK, sheen) {
  const { icon, canvas } = brand;
  const g = canvas.getContext('2d');
  g.clearRect(0, 0, ICON_PX, ICON_PX);
  // The tile fills the whole canvas: scale the 1024 icon so its tile maps to 0..ICON_PX.
  const s = ICON_PX / (icon.tile.w * icon.size);
  const ox = -icon.tile.x * icon.size * s;
  const r = icon.tile.r * icon.size * s;
  g.save();
  roundRect(g, 0, 0, ICON_PX, ICON_PX, r);
  g.clip();
  // Plain tile first, the bird glides in on its own layer, then the full icon (with its paper texture) takes over.
  g.globalAlpha = tileK;
  const grad = g.createLinearGradient(0, 0, ICON_PX, ICON_PX);
  grad.addColorStop(0, '#f2dcc5');
  grad.addColorStop(1, '#ecd2b8');
  g.fillStyle = grad;
  g.fillRect(0, 0, ICON_PX, ICON_PX);
  if (birdK > 0 && birdK < 1) {
    const e = easeOutCubic(birdK);
    g.globalAlpha = clamp(birdK * 2.2);
    const bs = 1.1 - 0.1 * e;
    const dx = -ICON_PX * 0.22 * (1 - e);
    const dy = ICON_PX * 0.04 * (1 - e);
    g.translate(ICON_PX / 2 + dx, ICON_PX / 2 + dy);
    g.scale(bs, bs);
    g.translate(-ICON_PX / 2, -ICON_PX / 2);
    g.drawImage(icon.bird, ox, ox, icon.size * s, icon.size * s);
  }
  g.restore();
  const fullK = tileK * smooth(inv(0.82, 1, birdK));
  if (fullK > 0) {
    g.save();
    roundRect(g, 0, 0, ICON_PX, ICON_PX, r);
    g.clip();
    g.globalAlpha = fullK;
    g.drawImage(icon.full, ox, ox, icon.size * s, icon.size * s);
    g.restore();
  }
  if (sheen > 0 && sheen < 1) {
    g.save();
    roundRect(g, 0, 0, ICON_PX, ICON_PX, r);
    g.clip();
    const x = lerp(-ICON_PX * 0.6, ICON_PX * 1.6, sheen);
    const grad = g.createLinearGradient(x - 160, 0, x + 160, ICON_PX * 0.35);
    grad.addColorStop(0, 'rgba(255,255,255,0)');
    grad.addColorStop(0.5, 'rgba(255,255,255,0.32)');
    grad.addColorStop(1, 'rgba(255,255,255,0)');
    g.fillStyle = grad;
    g.globalCompositeOperation = 'lighter';
    g.fillRect(0, 0, ICON_PX, ICON_PX);
    g.restore();
  }
}

function drawIcon(ctx, brand, cx, cy, size, rx, alpha) {
  const { shadow } = brand;
  const k = size / (ICON_PX * 0.5);
  ctx.save();
  ctx.globalAlpha = alpha * clamp(1 - rx * 1.4);
  const sw = shadow.canvas.width * k;
  const sh = shadow.canvas.height * k;
  ctx.drawImage(shadow.canvas, cx - sw / 2, cy - sh / 2 + size * 0.04 * (1 - Math.cos(rx)), sw, sh);
  ctx.restore();
  drawTilted(ctx, brand.canvas, cx, cy, size, size, rx, { alpha, strips: 100, dist: 2.6 });
}

function drawWord(ctx, text, x, y, t, { font, color, stagger = 0.035, rise = 22, align = 'center' }) {
  ctx.save();
  ctx.font = font;
  ctx.textBaseline = 'alphabetic';
  const chars = [...text];
  const widths = chars.map((c) => ctx.measureText(c).width);
  const total = ctx.measureText(text).width;
  let px = align === 'center' ? x - total / 2 : x;
  chars.forEach((c, i) => {
    const k = easeOutCubic(clamp((t - i * stagger) / 0.6));
    ctx.globalAlpha = k;
    ctx.fillStyle = color;
    ctx.fillText(c, px, y + rise * (1 - k));
    px += widths[i];
  });
  ctx.restore();
}

// Intro, local time t in [0, dur]. The last 0.55 s leaves (install comes in on top).
export function drawIntro(ctx, brand, t, dur) {
  const k = dur / 3;
  const leave = easeInCubic(inv(dur - 0.85, dur - 0.3, t));
  const tileP = spring(t - 0.1 * k, { omega: 9 / k, zeta: 0.78 });
  const birdP = clamp((t - 0.42 * k) / (0.75 * k));
  const sheen = inv(1.25 * k, 2.05 * k, t);
  composeIcon(brand, clamp(tileP * 1.6), birdP, sheen);
  const size = 250 * (0.6 + 0.4 * tileP) * (1 - 0.08 * leave);
  const rx = 0.85 * (1 - clamp(tileP));
  ctx.save();
  ctx.globalAlpha = 1 - leave;
  ctx.translate(0, -30 * leave);
  drawIcon(ctx, brand, W / 2, 462, size, rx, clamp(tileP * 2));
  drawWord(ctx, 'Crew', W / 2, 712, t - 0.95 * k, { font: '700 104px "Inter Display"', color: INK, stagger: 0.05 * k });
  ctx.restore();
}

// Outro, local time t from the start of its overlap with the last app scene.
export function drawOutro(ctx, brand, t, dur, credit = null) {
  const a = 0.75;
  const tileP = spring(t - a, { omega: 8.5, zeta: 0.8 });
  if (t < a) return;
  composeIcon(brand, 1, 1, inv(a + 0.6, a + 1.4, t));
  const size = 210 * (0.7 + 0.3 * tileP);
  drawIcon(ctx, brand, W / 2, 420, size, 0.7 * (1 - clamp(tileP)), clamp(tileP * 2));
  drawWord(ctx, 'Crew', W / 2, 628, t - a - 0.35, { font: '700 92px "Inter Display"', color: INK, stagger: 0.045 });
  // Tagline: the decision first, then who executes.
  ctx.save();
  ctx.font = '600 46px "Inter Display"';
  const p1 = 'Tu décides.';
  const p2 = 'Tes agents exécutent.';
  const sp = ctx.measureText(' ').width;
  const w1 = ctx.measureText(p1).width;
  const w2 = ctx.measureText(p2).width;
  const x0 = W / 2 - (w1 + sp + w2) / 2;
  ctx.restore();
  drawWord(ctx, p1, x0, 728, t - a - 0.85, { font: '600 46px "Inter Display"', color: INK, stagger: 0.018, rise: 14, align: 'left' });
  if (credit) {
    ctx.save();
    ctx.globalAlpha = 0.75 * smooth(inv(a + 1.8, a + 2.6, t));
    ctx.font = '500 17px Inter';
    ctx.fillStyle = MUTED;
    ctx.textAlign = 'center';
    ctx.fillText(credit, W / 2, 1040);
    ctx.restore();
  }
  drawWord(ctx, p2, x0 + w1 + sp, 728, t - a - 1.3, { font: '600 46px "Inter Display"', color: MUTED, stagger: 0.018, rise: 14, align: 'left' });
}
