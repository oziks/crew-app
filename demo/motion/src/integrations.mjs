// Notion and GitHub around Crew's window: small callouts with the apps' marks on the columns they feed, and
// stylized cards of a Notion page or a GitHub PR sliding in next to the row they belong to, a thin line to it.
// Drawn, not screenshots: layout cues only (a page title and its property rows; a PR, its checks, a review, its
// state), all fictional (Tidy, tidy/app). The marks are the app's own badges (app/Sources/InboxIDE/Links.swift,
// from Simple Icons, CC0 1.0).
import { Path2D } from '@napi-rs/canvas';
import { T, INK, MUTED, W, H, clipToStage, toScreen } from './stage.mjs';
import { clamp, inv, smooth, easeOutCubic, roundRect, lerp } from './util.mjs';

const MARKS = {
  github: 'M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12',
  notion: 'M4.459 4.208c.746.606 1.026.56 2.428.466l13.215-.793c.28 0 .047-.28-.046-.326L17.86 1.968c-.42-.326-.981-.7-2.055-.607L3.01 2.295c-.466.046-.56.28-.374.466zm.793 3.08v13.904c0 .747.373 1.027 1.214.98l14.523-.84c.841-.046.935-.56.935-1.167V6.354c0-.606-.233-.933-.748-.887l-15.177.887c-.56.047-.747.327-.747.933zm14.337.745c.093.42 0 .84-.42.888l-.7.14v10.264c-.608.327-1.168.514-1.635.514-.748 0-.935-.234-1.495-.933l-4.577-7.186v6.952L12.21 19s0 .84-1.168.84l-3.222.186c-.093-.186 0-.653.327-.746l.84-.233V9.854L7.822 9.76c-.094-.42.14-1.026.793-1.073l3.456-.233 4.764 7.279v-6.44l-1.215-.139c-.093-.514.28-.887.747-.933zM1.936 1.035l13.31-.98c1.634-.14 2.055-.047 3.082.7l4.249 2.986c.7.513.934.653.934 1.213v16.378c0 1.026-.373 1.634-1.68 1.726l-15.458.934c-.98.047-1.448-.093-1.962-.747l-3.129-4.06c-.56-.747-.793-1.306-.793-1.96V2.667c0-.839.374-1.54 1.447-1.632z',
};
const paths = {};
const markPath = (app) => (paths[app] ??= new Path2D(MARKS[app]));

export function drawMark(ctx, app, x, y, size, color = INK) {
  ctx.save();
  ctx.translate(x, y);
  ctx.scale(size / 24, size / 24);
  ctx.fillStyle = color;
  ctx.fill(markPath(app), app === 'notion' ? 'evenodd' : 'nonzero');
  ctx.restore();
}

// Status colours, as the app's own dots (Ink.status): only states get a colour.
const STATUS = {
  'Not started': '#8b9099',
  'In progress': '#e2a336',
  'In review': '#5b8def',
  'Ready for prod': '#4cc38a',
};
const GREEN = '#4cc38a';
const RED = '#ef5f5f';
const CARD = { w: 430, r: 14, pad: 22 };
const LINE = 'rgba(237,238,240,0.55)';

// ---------- what each scene shows (clip times; a mark is a rect the app recorded in <scene>.json) ----------

// waiting: the two columns Notion and GitHub fill, named on a beat. sync: the merged PR, then the Notion page whose
// status moves. fix: the Notion page the agent starts from. ci: the PR, red, then green and approved after tidy-bot's
// review.
// Each beat hangs on a moment of its clip: a mark (Demo.swift mark, its nth sighting) or a key (its label), plus
// `after` seconds. One at a time, each on screen 2 bars (3 s at 160 BPM), entering and leaving on a bar line.
export const BEATS = {
  waiting: [
    { kind: 'callout', app: 'github', label: 'GitHub', sub: 'PR, CI, revues', mark: 'col-pr', after: 0.4, align: 'end' },
    { kind: 'callout', app: 'notion', label: 'Notion', sub: 'tickets, statuts', mark: 'col-notion', after: 0.4, align: 'start' },
  ],
  sync: [
    { kind: 'card', app: 'github', card: 'pr468', mark: 'pr-106', after: 0.1, y: 500 },
    { kind: 'card', app: 'notion', card: 'page106', mark: 'notion-106', after: 0.1, flip: 0.3, y: 470 },
    // The time jump to the reminder: a title over the window while the next morning comes in.
    { kind: 'title', text: 'Le lendemain, 10:00', mark: 'next-day', after: 0 },
  ],
  fix: [
    // The side panel's Notion row, while the agent reads the page (its rect, measured on the clip, does not move).
    { kind: 'card', app: 'notion', card: 'page104', key: '⌘↵', after: 1.0, rect: { x: 2290, y: 466, w: 340, h: 40 }, side: 'left', y: 300 },
  ],
  ci: [
    { kind: 'card', app: 'github', card: 'pr479red', mark: 'side-pr-479', nth: 0, after: 1.0, side: 'left', y: 250 },
    { kind: 'card', app: 'github', card: 'pr479green', mark: 'side-pr-479', nth: 1, after: 0.1, side: 'left', y: 250, flip: 0.25 },
  ],
};

const BEAT_BARS = 2;

// Where a beat starts in its clip, and on what: null when its clip never got there.
function anchor(clip, b) {
  let rect = b.rect ?? null;
  let t = null;
  if (b.mark) {
    const hits = (clip.marks ?? []).filter((m) => m.name === b.mark);
    const m = hits[b.nth ?? 0];
    if (!m) return null;
    rect = rect ?? m;
    t = m.t;
  } else if (b.key) {
    const k = (clip.keys ?? []).find((x) => x.text === b.key);
    if (!k) return null;
    t = k.t;
  }
  return t == null || !rect ? null : { t: t + (b.after ?? 0), rect };
}

const CARDS = {
  pr468: { title: 'fix(pins): keep pinned order on reload', number: 468, state: 'Mergée', checks: [['test', 'ok'], ['lint', 'ok'], ['build', 'ok']],
    review: { by: 'tidy-bot', text: 'Ordre conservé au rechargement, test ajouté.', state: 'Approuvée' } },
  pr479red: { title: 'fix(search): leave archived notes out of results', number: 479, state: 'Ouverte', checks: [['test', 'fail'], ['lint', 'ok'], ['build', 'ok']],
    review: { by: 'tidy-bot', text: 'Revue en attente de la CI.', state: 'En attente' } },
  pr479green: { title: 'fix(search): leave archived notes out of results', number: 479, state: 'Ouverte', checks: [['test', 'ok'], ['lint', 'ok'], ['build', 'ok']],
    review: { by: 'tidy-bot', text: 'Dis dans le test pourquoi n1 n’est plus archivée.', state: 'Approuvée', resolved: true }, from: 'pr479red' },
  page106: { title: 'Notes épinglées : l’ordre change après un rechargement', crumb: 'Tidy / Éditeur', status: ['In review', 'Ready for prod'],
    props: [['Owner', 'Inès'], ['PR', '#468']] },
  page104: { title: 'Export CSV : les accents disparaissent dans Excel', crumb: 'Tidy / Export v2', status: ['Not started'], read: true,
    props: [['Signalé par', 'Sami'], ['Owner', 'Léa']],
    body: 'Les exports CSV ouverts dans Excel affichent « Ã© » à la place des accents. Un client de Lyon est bloqué.' },
};

// The beats of an app scene in its output time: each on the next bar line, never before what it shows is on screen
// nor before the previous one left, and leaving on a bar line.
export function planBeats(scene, beat = null) {
  const bar = scene.bar ?? null;
  const len = bar ? BEAT_BARS * bar : 3;
  let free = -Infinity;
  const out = [];
  for (const b of BEATS[scene.name] ?? []) {
    const at = anchor(scene.clip, b);
    if (!at) continue;
    let t = Math.max(scene.toOut(at.t), free);
    if (bar) t = Math.ceil((scene.start + t - 0.01) / bar) * bar - scene.start;
    out.push({ ...b, t, dur: len, rect: at.rect });
    free = t + len + 0.4;
  }
  return out;
}

// Clip-time stretches the beats need at 1x (so a card is not sped through): from its moment, long enough for a late
// bar line and its 2 bars.
export const beatIntervals = (clip) => (BEATS[clip.name] ?? []).map((b) => anchor(clip, b)).filter(Boolean)
  .map(({ t }) => [t - 0.3, t + 8]);

// ---------- drawing ----------

// Where a beat's target is at this moment: its latest tracked sighting (a row moves when its list re-sorts), else the
// rect it was marked at.
function live(scene, b, lt) {
  if (!b.mark || !scene.clipAt) return b.rect;
  const ct = scene.clipAt(lt);
  let r = null;
  for (const x of scene.clip.tracks ?? []) {
    if (x.t > ct) break;
    if (x.name === b.mark) r = x;
  }
  return r ?? b.rect;
}

export function drawBeats(ctx, scene, lt, cam, alpha = 1) {
  for (const b of scene.beats ?? []) {
    const age = lt - b.t;
    if (age < -0.05 || age > b.dur + 0.5) continue;
    const a = smooth(inv(0, 0.35, age)) * (1 - smooth(inv(b.dur, b.dur + 0.4, age))) * alpha;
    if (a <= 0.01) continue;
    const r = live(scene, b, lt);
    const p0 = clipToStage(scene.clip, r.x, r.y);
    const p1 = clipToStage(scene.clip, r.x + r.w, r.y + r.h);
    const s0 = toScreen(cam, p0.x, p0.y);
    const s1 = toScreen(cam, p1.x, p1.y);
    const target = { x: s0.x, y: s0.y, w: s1.x - s0.x, h: s1.y - s0.y };
    if (b.kind === 'title') drawTitle(ctx, b, age, a);
    else if (b.kind === 'callout') drawCallout(ctx, b, target, age, a);
    else drawCardBeat(ctx, b, target, age, a);
  }
}

// A title in the middle of the picture, on a dark pill: a jump in time.
function drawTitle(ctx, b, age, a) {
  const k = easeOutCubic(inv(0, 0.5, age));
  ctx.save();
  ctx.globalAlpha = a;
  ctx.font = '600 44px Inter';
  const w = ctx.measureText(b.text).width + 80;
  const h = 92;
  const x = (W - w) / 2;
  const y = H / 2 - h / 2 + 14 * (1 - k);
  ctx.fillStyle = 'rgba(8, 10, 14, 0.86)';
  roundRect(ctx, x, y, w, h, 22);
  ctx.fill();
  ctx.fillStyle = INK;
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  ctx.fillText(b.text, W / 2, y + h / 2 + 2);
  ctx.restore();
}

// A small pill with the app's mark above a column header, a short line down to it.
function drawCallout(ctx, b, target, age, a) {
  const k = easeOutCubic(inv(0, 0.45, age));
  const cx = target.x + target.w / 2;
  const headerTop = target.y;
  ctx.save();
  ctx.globalAlpha = a;
  ctx.font = '600 21px Inter';
  const lw = ctx.measureText(b.label).width;
  ctx.font = '500 17px Inter';
  const sw = b.sub ? ctx.measureText(b.sub).width + 14 : 0;
  const w = 20 + 22 + 10 + lw + sw + 20;
  const h = 42;
  const y = headerTop - 74 + 10 * (1 - k);
  // Two neighbour columns: one pill ends over its column, the other starts over its own.
  const x = b.align === 'end' ? cx + 34 - w : b.align === 'start' ? cx - 34 : cx - w / 2;
  // The line, drawn down as the pill lands.
  const ly0 = y + h;
  const ly1 = lerp(ly0, headerTop + 4, smooth(inv(0.15, 0.55, age)));
  ctx.strokeStyle = LINE;
  ctx.lineWidth = 1.5;
  ctx.beginPath();
  ctx.moveTo(cx, ly0);
  ctx.lineTo(cx, ly1);
  ctx.stroke();
  if (ly1 > ly0 + 2) {
    ctx.fillStyle = INK;
    ctx.beginPath();
    ctx.arc(cx, ly1, 3, 0, Math.PI * 2);
    ctx.fill();
  }
  pill(ctx, x, y, w, h);
  drawMark(ctx, b.app, x + 20, y + (h - 22) / 2, 22, INK);
  ctx.textBaseline = 'middle';
  ctx.fillStyle = INK;
  ctx.font = '600 21px Inter';
  ctx.fillText(b.label, x + 52, y + h / 2 + 1);
  if (b.sub) {
    ctx.fillStyle = MUTED;
    ctx.font = '500 17px Inter';
    ctx.fillText(b.sub, x + 52 + lw + 14, y + h / 2 + 1);
  }
  ctx.restore();
}

function pill(ctx, x, y, w, h) {
  ctx.save();
  ctx.shadowColor = `rgba(${T.shadow},0.45)`;
  ctx.shadowBlur = 24;
  ctx.shadowOffsetY = 6;
  roundRect(ctx, x, y, w, h, h / 2);
  ctx.fillStyle = T.pill;
  ctx.fill();
  ctx.restore();
  roundRect(ctx, x + 0.5, y + 0.5, w - 1, h - 1, h / 2);
  ctx.lineWidth = 1;
  ctx.strokeStyle = T.pillRim;
  ctx.stroke();
}

// A Notion page or a GitHub PR card, beside the target, a line from its edge to the target.
function drawCardBeat(ctx, b, target, age, a) {
  const card = CARDS[b.card];
  const h = b.app === 'notion' ? notionHeight(card) : githubHeight(card);
  const side = b.side ?? (target.x + target.w / 2 > 960 ? 'left' : 'right');
  const x = side === 'left' ? 96 : 1920 - 96 - CARD.w;
  const y = b.y ?? 170;
  const k = easeOutCubic(inv(0, 0.5, age));
  const dx = (side === 'left' ? -1 : 1) * 40 * (1 - k);
  // The line: from the card's inner edge to the target's near side, drawn out after the card lands.
  const from = { x: side === 'left' ? x + CARD.w : x, y: y + Math.min(h / 2, 90) };
  const to = { x: side === 'left' ? target.x - 6 : target.x + target.w + 6, y: target.y + target.h / 2 };
  const grow = smooth(inv(0.2, 0.65, age));
  ctx.save();
  ctx.globalAlpha = a;
  ctx.strokeStyle = LINE;
  ctx.lineWidth = 1.5;
  ctx.setLineDash([]);
  const mx = (from.x + to.x) / 2;
  const pt = (t) => {
    // A soft S curve: out horizontally, in horizontally.
    const u = 1 - t;
    return {
      x: u * u * u * from.x + 3 * u * u * t * mx + 3 * u * t * t * mx + t * t * t * to.x,
      y: u * u * u * from.y + 3 * u * u * t * from.y + 3 * u * t * t * to.y + t * t * t * to.y,
    };
  };
  if (grow > 0.01) {
    ctx.beginPath();
    const n = 40;
    for (let i = 0; i <= n * grow; i++) {
      const p = pt(i / n);
      if (i === 0) ctx.moveTo(p.x + dx, p.y);
      else ctx.lineTo(p.x, p.y);
    }
    ctx.stroke();
    if (grow > 0.98) {
      // The target, ringed.
      ctx.lineWidth = 1.5;
      roundRect(ctx, target.x - 6, target.y - 4, target.w + 12, target.h + 8, 8);
      ctx.stroke();
    }
  }
  ctx.translate(dx, 0);
  shell(ctx, x, y, CARD.w, h);
  if (b.app === 'notion') drawNotion(ctx, card, x, y, age, b.flip);
  else drawGitHub(ctx, card, x, y, age, b.flip);
  ctx.restore();
}

function shell(ctx, x, y, w, h) {
  ctx.save();
  ctx.shadowColor = `rgba(${T.shadow},0.55)`;
  ctx.shadowBlur = 40;
  ctx.shadowOffsetY = 14;
  roundRect(ctx, x, y, w, h, CARD.r);
  ctx.fillStyle = '#1b1c20';
  ctx.fill();
  ctx.restore();
  roundRect(ctx, x + 0.5, y + 0.5, w - 1, h - 1, CARD.r);
  ctx.lineWidth = 1;
  ctx.strokeStyle = 'rgba(255,255,255,0.13)';
  ctx.stroke();
}

function wrap(ctx, text, width) {
  const words = text.split(' ');
  const lines = [];
  let line = '';
  for (const w of words) {
    const next = line ? `${line} ${w}` : w;
    if (ctx.measureText(next).width > width && line) {
      lines.push(line);
      line = w;
    } else line = next;
  }
  if (line) lines.push(line);
  return lines;
}

function header(ctx, app, x, y, name, crumb) {
  drawMark(ctx, app, x + CARD.pad, y + 20, 18, INK);
  ctx.textBaseline = 'middle';
  ctx.font = '600 16px Inter';
  ctx.fillStyle = INK;
  ctx.fillText(name, x + CARD.pad + 28, y + 30);
  const nw = ctx.measureText(name).width;
  ctx.font = '500 15px Inter';
  ctx.fillStyle = MUTED;
  ctx.fillText(crumb, x + CARD.pad + 28 + nw + 10, y + 30);
  ctx.fillStyle = 'rgba(255,255,255,0.08)';
  ctx.fillRect(x, y + 56, CARD.w, 1);
}

// ---------- Notion: a page, its title, its property rows, the Status pill ----------

function notionHeight(card) {
  return 158 + 38 * card.props.length + (card.body ? 30 + 47 + 20 : 28);
}

function statusPill(ctx, status, x, y, alpha = 1, dy = 0) {
  ctx.save();
  ctx.globalAlpha *= alpha;
  ctx.font = '500 15px Inter';
  const w = ctx.measureText(status).width + 34;
  roundRect(ctx, x, y - 13 + dy, w, 26, 6);
  ctx.fillStyle = 'rgba(255,255,255,0.07)';
  ctx.fill();
  ctx.fillStyle = STATUS[status] ?? MUTED;
  ctx.beginPath();
  ctx.arc(x + 13, y + dy, 4, 0, Math.PI * 2);
  ctx.fill();
  ctx.fillStyle = INK;
  ctx.textBaseline = 'middle';
  ctx.fillText(status, x + 24, y + 1 + dy);
  ctx.restore();
  return w;
}

function drawNotion(ctx, card, x, y, age, flipAt) {
  header(ctx, 'notion', x, y, 'Notion', card.crumb);
  ctx.font = '700 21px "Inter Display"';
  const lines = wrap(ctx, card.title, CARD.w - 2 * CARD.pad).slice(0, 2);
  ctx.fillStyle = INK;
  ctx.textBaseline = 'alphabetic';
  lines.forEach((l, i) => ctx.fillText(l, x + CARD.pad, y + 56 + 36 + i * 27));
  let ry = y + 56 + 20 + 56 + 26;
  const label = (text, yy) => {
    ctx.font = '500 15px Inter';
    ctx.fillStyle = MUTED;
    ctx.textBaseline = 'middle';
    ctx.fillText(text, x + CARD.pad, yy);
  };
  // Status, flipping to its new value: the old pill rises out, the new one rises in, the row glows once.
  label('Status', ry);
  const vx = x + CARD.pad + 130;
  const [before, after] = card.status;
  if (after && flipAt != null) {
    const f = smooth(inv(flipAt, flipAt + 0.3, age));
    const glow = Math.sin(Math.PI * clamp((age - flipAt) / 0.9));
    if (glow > 0) {
      ctx.save();
      ctx.globalAlpha *= 0.5 * glow;
      roundRect(ctx, x + 8, ry - 18, CARD.w - 16, 36, 8);
      ctx.fillStyle = 'rgba(76,195,138,0.16)';
      ctx.fill();
      ctx.restore();
    }
    if (f < 1) statusPill(ctx, before, vx, ry, 1 - f, -10 * f);
    if (f > 0) statusPill(ctx, after, vx, ry, f, 10 * (1 - f));
  } else statusPill(ctx, before, vx, ry);
  for (const [k, v] of card.props) {
    ry += 38;
    label(k, ry);
    ctx.font = '500 15px Inter';
    ctx.fillStyle = INK;
    ctx.fillText(v, vx, ry);
  }
  if (card.body) {
    ry += 30;
    ctx.fillStyle = 'rgba(255,255,255,0.08)';
    ctx.fillRect(x + CARD.pad, ry, CARD.w - 2 * CARD.pad, 1);
    ctx.font = '400 15px Inter';
    ctx.fillStyle = MUTED;
    ctx.textBaseline = 'alphabetic';
    wrap(ctx, card.body, CARD.w - 2 * CARD.pad).slice(0, 2).forEach((l, i) => ctx.fillText(l, x + CARD.pad, ry + 26 + i * 21));
  }
  if (card.read) {
    // The agent's read of the page: a small tag, top right.
    const k = smooth(inv(0.5, 0.9, age));
    ctx.save();
    ctx.globalAlpha *= k;
    ctx.font = '600 13px Inter';
    const text = 'Lu par l’agent';
    const w = ctx.measureText(text).width + 26;
    roundRect(ctx, x + CARD.w - CARD.pad - w, y + 17, w, 26, 13);
    ctx.fillStyle = 'rgba(43,98,238,0.22)';
    ctx.fill();
    ctx.fillStyle = '#9db8ff';
    ctx.textBaseline = 'middle';
    ctx.fillText(text, x + CARD.w - CARD.pad - w + 13, y + 31);
    ctx.restore();
  }
}

// ---------- GitHub: a PR, its state, its checks, the review bot's verdict ----------

function githubHeight(card) {
  return 148 + 32 * card.checks.length + 4 + 78;
}

function check(ctx, state, x, y) {
  ctx.save();
  ctx.lineWidth = 2.2;
  ctx.lineCap = 'round';
  if (state === 'ok') {
    ctx.strokeStyle = GREEN;
    ctx.beginPath();
    ctx.moveTo(x - 6, y);
    ctx.lineTo(x - 2, y + 4);
    ctx.lineTo(x + 6, y - 5);
    ctx.stroke();
  } else if (state === 'fail') {
    ctx.strokeStyle = RED;
    ctx.beginPath();
    ctx.moveTo(x - 5, y - 5);
    ctx.lineTo(x + 5, y + 5);
    ctx.moveTo(x + 5, y - 5);
    ctx.lineTo(x - 5, y + 5);
    ctx.stroke();
  }
  ctx.restore();
}

function drawGitHub(ctx, card, x, y, age, flipAt) {
  header(ctx, 'github', x, y, 'tidy/app', `#${card.number}`);
  // State chip, top right: neutral, the word carries it.
  ctx.font = '600 13px Inter';
  const sw = ctx.measureText(card.state).width + 26;
  roundRect(ctx, x + CARD.w - CARD.pad - sw, y + 17, sw, 26, 13);
  ctx.fillStyle = 'rgba(255,255,255,0.09)';
  ctx.fill();
  ctx.fillStyle = INK;
  ctx.textBaseline = 'middle';
  ctx.fillText(card.state, x + CARD.w - CARD.pad - sw + 13, y + 31);
  ctx.font = '600 17px "JetBrains Mono"';
  ctx.fillStyle = INK;
  const title = wrap(ctx, card.title, CARD.w - 2 * CARD.pad).slice(0, 2);
  ctx.textBaseline = 'alphabetic';
  title.forEach((l, i) => ctx.fillText(l, x + CARD.pad, y + 56 + 34 + i * 24));
  // Checks: the old states turn into the new ones at flipAt.
  const prev = card.from ? CARDS[card.from] : null;
  const f = prev && flipAt != null ? smooth(inv(flipAt, flipAt + 0.3, age)) : 1;
  let ry = y + 56 + 20 + 56 + 16;
  ctx.font = '500 15px Inter';
  card.checks.forEach(([name, state], i) => {
    const old = prev?.checks[i]?.[1];
    const base = ctx.globalAlpha;
    if (old && old !== state && f < 1) {
      ctx.globalAlpha = base * (1 - f);
      check(ctx, old, x + CARD.pad + 8, ry);
      ctx.globalAlpha = base * f;
    }
    check(ctx, state, x + CARD.pad + 8, ry);
    ctx.globalAlpha = base;
    ctx.fillStyle = INK;
    ctx.textBaseline = 'middle';
    ctx.fillText(name, x + CARD.pad + 26, ry);
    ctx.fillStyle = MUTED;
    ctx.fillText('CI', x + CARD.w - CARD.pad - ctx.measureText('CI').width, ry);
    ry += 32;
  });
  // The review bot: avatar, name, its comment, its verdict.
  ry += 4;
  ctx.fillStyle = 'rgba(255,255,255,0.08)';
  ctx.fillRect(x + CARD.pad, ry - 10, CARD.w - 2 * CARD.pad, 1);
  const r = card.review;
  ctx.fillStyle = '#2a2c31';
  ctx.beginPath();
  ctx.arc(x + CARD.pad + 13, ry + 20, 13, 0, Math.PI * 2);
  ctx.fill();
  ctx.fillStyle = INK;
  ctx.font = '700 13px Inter';
  ctx.textAlign = 'center';
  ctx.fillText('t', x + CARD.pad + 13, ry + 21);
  ctx.textAlign = 'left';
  ctx.font = '600 15px Inter';
  ctx.fillText(r.by, x + CARD.pad + 36, ry + 12);
  const bw = ctx.measureText(r.by).width;
  ctx.font = '500 12px Inter';
  ctx.fillStyle = MUTED;
  ctx.fillText('bot de revue', x + CARD.pad + 36 + bw + 8, ry + 13);
  ctx.font = '400 15px Inter';
  ctx.fillStyle = r.resolved && f > 0.5 ? MUTED : INK;
  const tl = wrap(ctx, r.text, CARD.w - 2 * CARD.pad - 36).slice(0, 2);
  tl.forEach((l, i) => ctx.fillText(l, x + CARD.pad + 36, ry + 36 + i * 20));
  if (r.resolved && f > 0.5) {
    ctx.strokeStyle = MUTED;
    ctx.lineWidth = 1;
    tl.forEach((l, i) => {
      ctx.beginPath();
      ctx.moveTo(x + CARD.pad + 36, ry + 36 + i * 20);
      ctx.lineTo(x + CARD.pad + 36 + ctx.measureText(l).width, ry + 36 + i * 20);
      ctx.stroke();
    });
  }
  // Verdict, right of the bot's name.
  const verdict = prev && f < 0.5 ? prev.review.state : r.state;
  const ok = verdict === 'Approuvée';
  ctx.font = '600 13px Inter';
  const vw = ctx.measureText(verdict).width + (ok ? 40 : 24);
  const vx = x + CARD.w - CARD.pad - vw;
  roundRect(ctx, vx, ry - 1, vw, 24, 12);
  ctx.fillStyle = ok ? 'rgba(76,195,138,0.16)' : 'rgba(255,255,255,0.08)';
  ctx.fill();
  if (ok) check(ctx, 'ok', vx + 17, ry + 11);
  ctx.fillStyle = ok ? GREEN : MUTED;
  ctx.fillText(verdict, vx + (ok ? 30 : 12), ry + 12);
}
