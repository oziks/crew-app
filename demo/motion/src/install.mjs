// The install scene, drawn entirely here: a terminal clones and builds Crew, then the icon drops into a mini Dock.
import { W, T, makeShadow } from './stage.mjs';
import { clamp, inv, easeOutCubic, easeInCubic, smooth, roundRect, lerp } from './util.mjs';

const TERM = { w: 1180, h: 540 };
const TERM_C = { x: W / 2, y: 500 };
const LINE = 33;
const FONT = '21px "JetBrains Mono"';
const { text: INK, muted: MUTED, dim: DIM, green: GREEN, prompt: ACCENT } = T.term;

const CLONE = 'git clone <repo> crew && cd crew';
const BUILD = 'app/build.sh install';
const FILES = [
  'InboxCore/Store.swift', 'InboxCore/Topics.swift', 'InboxCore/TicketActions.swift', 'InboxCore/Agents.swift',
  'InboxUI/Theme.swift', 'InboxUI/Parts.swift', 'InboxUI/Runner.swift', 'InboxUI/Code.swift',
  'InboxIDE/Tabs.swift', 'InboxIDE/Palette.swift', 'InboxIDE/Cards.swift', 'InboxIDE/Pilot.swift',
  'InboxIDE/Browser.swift', 'InboxIDE/Settings.swift', 'InboxPanel/Panel.swift', 'InboxIDE/App.swift',
];
const STEPS = 48;

export const DOCK = { y: 1000, icon: 64, gap: 14, slots: 5 };

export function makeInstall() {
  return { shadow: makeShadow(TERM.w, TERM.h, 14, { pad: 150, deep: 0.17, dy: 30, blur: 64 }) };
}

// Terminal lines at local time t (seconds, already scaled to the 6 s script).
function script(t) {
  const lines = [];
  const typed = (text, t0, cps) => text.slice(0, Math.max(0, Math.floor((t - t0) * cps)));
  const prompt = (dir, cmd, t0, cps) => {
    if (t < t0) return null;
    const shown = typed(cmd, t0 + 0.12, cps);
    return { segs: [{ text: dir, color: ACCENT, bold: true }, { text: ' $ ', color: DIM }, { text: shown, color: INK }], typing: shown.length < cmd.length || null };
  };
  const push = (l) => l && lines.push(l);
  push(prompt('~', CLONE, 0.25, 62));
  const out = (t0, text, color = MUTED) => t >= t0 && lines.push({ segs: [{ text, color }] });
  out(1.28, "Cloning into 'crew'...");
  out(1.36, 'remote: Enumerating objects: 4213, done.');
  if (t >= 1.44) {
    const p = Math.round(100 * smooth(inv(1.44, 1.8, t)));
    const n = Math.round((4213 * p) / 100);
    lines.push({ segs: [{ text: `Receiving objects: ${String(p).padStart(3)}% (${n}/4213), 8.12 MiB | 31.4 MiB/s${p === 100 ? ', done.' : ''}`, color: MUTED }] });
  }
  out(1.86, 'Resolving deltas: 100% (2871/2871), done.');
  push(prompt('~/crew', BUILD, 2.0, 60));
  out(2.5, 'Fetching engine dependencies... added 214 packages in 2s', MUTED);
  if (t >= 2.6) {
    const p = inv(2.6, 3.65, t);
    const n = Math.max(1, Math.round(STEPS * easeOutCubic(p) ** 1.2));
    const f = FILES[Math.floor(p * 40) % FILES.length];
    const done = n >= STEPS;
    lines.push({ segs: [{ text: `[${String(n).padStart(2)}/${STEPS}] `, color: DIM }, { text: done ? 'Linking Crew' : `Compiling ${f}`, color: MUTED }] });
  }
  out(3.72, 'Build complete! (11.84s)', INK);
  out(3.82, 'Bundling Crew.app: icon, Info.plist, signature');
  if (t >= 3.98) lines.push({ segs: [{ text: 'Crew.app installé ', color: INK, bold: true }, { text: '✓', color: GREEN, bold: true }], pop: t - 3.98 });
  return lines;
}

// Terminal window, with an enter (from below) and a leave driven by the app launch.
export function drawTerminal(ctx, inst, t, dur, leaveK) {
  const k = dur / 6;
  const st = t / k; // script time
  const enter = easeOutCubic(clamp((t - 0.2) / 0.75));
  const alpha = enter * (1 - leaveK);
  if (alpha <= 0) return;
  const scale = (0.95 + 0.05 * enter) * (1 - 0.06 * leaveK);
  ctx.save();
  ctx.globalAlpha = alpha;
  ctx.translate(TERM_C.x, TERM_C.y + 40 * (1 - enter) - 20 * leaveK);
  ctx.scale(scale, scale);
  const x = -TERM.w / 2;
  const y = -TERM.h / 2;
  const sh = inst.shadow;
  ctx.drawImage(sh.canvas, x - sh.pad, y - sh.pad);
  ctx.save();
  roundRect(ctx, x, y, TERM.w, TERM.h, 14);
  ctx.clip();
  ctx.fillStyle = T.term.bg;
  ctx.fillRect(x, y, TERM.w, TERM.h);
  ctx.fillStyle = T.term.bar;
  ctx.fillRect(x, y, TERM.w, 46);
  ctx.fillStyle = T.term.line;
  ctx.fillRect(x, y + 46, TERM.w, 1);
  ['#ff5f57', '#febc2e', '#28c840'].forEach((c, i) => {
    ctx.beginPath();
    ctx.arc(x + 24 + i * 21, y + 23, 6.5, 0, Math.PI * 2);
    ctx.fillStyle = c;
    ctx.fill();
  });
  ctx.font = '500 15px Inter';
  ctx.fillStyle = MUTED;
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.fillText(st < 1.95 ? 'zsh' : 'crew: zsh', 0, y + 23);
  ctx.textAlign = 'left';
  ctx.textBaseline = 'alphabetic';

  const lines = script(st);
  const top = y + 46 + 40;
  const maxLines = Math.floor((TERM.h - 46 - 40) / LINE);
  const scroll = Math.max(0, lines.length - maxLines);
  lines.forEach((l, i) => {
    const ly = top + (i - scroll) * LINE + 6;
    if (ly < y + 50) return;
    let lx = x + 32;
    ctx.save();
    if (l.pop !== undefined) {
      const p = easeOutCubic(clamp(l.pop / 0.35));
      ctx.globalAlpha *= p;
      ctx.translate(0, 6 * (1 - p));
    }
    for (const s of l.segs) {
      ctx.font = `${s.bold ? '700 ' : ''}${FONT}`;
      ctx.fillStyle = s.color;
      ctx.fillText(s.text, lx, ly);
      lx += ctx.measureText(s.text).width;
    }
    ctx.restore();
    // The block cursor sits after the line being typed, and after the last line otherwise.
    const isLast = i === lines.length - 1;
    if ((l.typing || (isLast && !l.pop)) && (l.typing || Math.floor(st * 2.2) % 2 === 0)) {
      ctx.fillStyle = T.term.caret;
      ctx.fillRect(lx + 2, ly - 18, 11, 23);
    }
  });
  ctx.restore();
  ctx.lineWidth = 1;
  ctx.strokeStyle = T.rim;
  roundRect(ctx, x + 0.5, y + 0.5, TERM.w - 1, TERM.h - 1, 14);
  ctx.stroke();
  ctx.restore();
}

// Neutral stand-in apps for the Dock, so Crew is the only real icon in it.
function drawStandIn(ctx, i, x, y, s) {
  ctx.save();
  roundRect(ctx, x, y, s, s, s * 0.225);
  const g = ctx.createLinearGradient(0, y, 0, y + s);
  const dark = i === 1;
  const [c0, c1] = dark ? T.dock.tileDark : T.dock.tile;
  g.addColorStop(0, c0);
  g.addColorStop(1, c1);
  ctx.fillStyle = g;
  ctx.fill();
  ctx.lineWidth = 1;
  ctx.strokeStyle = T.dock.rim;
  ctx.stroke();
  ctx.translate(x + s / 2, y + s / 2);
  ctx.strokeStyle = dark ? T.dock.glyphDark : T.dock.glyph;
  ctx.fillStyle = ctx.strokeStyle;
  ctx.lineWidth = s * 0.06;
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  if (i === 0) {
    roundRect(ctx, -s * 0.28, -s * 0.2, s * 0.56, s * 0.42, s * 0.06);
    ctx.stroke();
    ctx.beginPath();
    ctx.moveTo(-s * 0.28, -s * 0.08);
    ctx.lineTo(s * 0.28, -s * 0.08);
    ctx.stroke();
  } else if (i === 1) {
    ctx.beginPath();
    ctx.moveTo(-s * 0.2, -s * 0.12);
    ctx.lineTo(-s * 0.06, 0);
    ctx.lineTo(-s * 0.2, s * 0.12);
    ctx.moveTo(0, s * 0.14);
    ctx.lineTo(s * 0.18, s * 0.14);
    ctx.stroke();
  } else if (i === 2) {
    ctx.beginPath();
    ctx.arc(0, 0, s * 0.27, 0, Math.PI * 2);
    ctx.stroke();
    ctx.beginPath();
    ctx.moveTo(s * 0.12, -s * 0.12);
    ctx.lineTo(-s * 0.04, -s * 0.04);
    ctx.lineTo(-s * 0.12, s * 0.12);
    ctx.lineTo(s * 0.04, s * 0.04);
    ctx.closePath();
    ctx.fill();
  } else {
    for (let k = 0; k < 3; k++) {
      ctx.beginPath();
      ctx.moveTo(-s * 0.24, (k - 1) * s * 0.15);
      ctx.lineTo(s * 0.24, (k - 1) * s * 0.15);
      ctx.stroke();
    }
  }
  ctx.restore();
}

export function dockSlot(i) {
  const n = DOCK.slots;
  const total = n * DOCK.icon + (n - 1) * DOCK.gap + 12; // + the separator gap
  const x0 = W / 2 - total / 2;
  const x = x0 + i * (DOCK.icon + DOCK.gap) + (i === n - 1 ? 12 : 0);
  return { x, y: DOCK.y - DOCK.icon / 2, cx: x + DOCK.icon / 2, cy: DOCK.y };
}

// The Dock slides up, Crew's icon falls into the last slot, bounces like a launching app, then gets its dot.
// Returns the icon's center for the window that opens from it.
export function drawDock(ctx, brandIcon, t, dur, leaveK) {
  const k = dur / 6;
  const st = t / k;
  const show = easeOutCubic(inv(3.95, 4.45, st));
  if (show <= 0) return dockSlot(DOCK.slots - 1);
  const alpha = show * (1 - leaveK);
  const n = DOCK.slots;
  const first = dockSlot(0);
  const last = dockSlot(n - 1);
  const pad = 12;
  const bx = first.x - pad;
  const bw = last.x + DOCK.icon - first.x + pad * 2;
  const by = DOCK.y - DOCK.icon / 2 - pad;
  const bh = DOCK.icon + pad * 2;
  ctx.save();
  ctx.globalAlpha = alpha;
  ctx.translate(0, 70 * (1 - show) + 40 * easeInCubic(leaveK));
  ctx.save();
  ctx.shadowColor = `rgba(${T.shadow},${T.shadowDeep * 0.8})`;
  ctx.shadowBlur = 34;
  ctx.shadowOffsetY = 10;
  roundRect(ctx, bx, by, bw, bh, 26);
  ctx.fillStyle = T.dock.glass;
  ctx.fill();
  ctx.restore();
  roundRect(ctx, bx + 0.5, by + 0.5, bw - 1, bh - 1, 26);
  ctx.strokeStyle = T.dock.rim;
  ctx.lineWidth = 1;
  ctx.stroke();
  for (let i = 0; i < n - 1; i++) {
    const s = dockSlot(i);
    drawStandIn(ctx, i % 4, s.x, s.y, DOCK.icon);
  }
  const sep = dockSlot(n - 2);
  ctx.fillStyle = T.dock.sep;
  ctx.fillRect(sep.x + DOCK.icon + (DOCK.gap + 12) / 2, by + 18, 1, bh - 36);

  // Crew falls from the terminal's last line into the last slot, then bounces twice.
  const fall = inv(4.15, 4.6, st);
  let iy;
  if (st < 4.6) {
    const e = easeInCubic(fall);
    iy = lerp(DOCK.y - 300, DOCK.y, e);
  } else {
    const bt = (st - 4.6) * (k < 0.8 ? 1.6 : 1);
    const b = bt < 0.42 ? Math.sin((bt / 0.42) * Math.PI) * 34 : bt < 0.76 ? Math.sin(((bt - 0.42) / 0.34) * Math.PI) * 13 : 0;
    iy = DOCK.y - b;
  }
  const ia = clamp(fall * 4);
  if (ia > 0) {
    const s = DOCK.icon * 1.2; // the 1024 PNG has transparent margins around the tile
    ctx.globalAlpha = alpha * ia;
    ctx.drawImage(brandIcon.full, last.cx - s / 2, iy - s / 2, s, s);
    const dot = clamp((st - 4.75) / 0.25);
    ctx.globalAlpha = alpha * dot;
    ctx.beginPath();
    ctx.arc(last.cx, by + bh - 6, 2.6, 0, Math.PI * 2);
    ctx.fillStyle = T.dock.dot;
    ctx.fill();
  }
  ctx.restore();
  return { x: last.cx, y: iy + 40 * easeInCubic(leaveK) };
}

