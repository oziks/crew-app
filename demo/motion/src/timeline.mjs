// The two cuts: which scenes, how long, where they overlap, and each app scene's camera and cursor paths.
import { loadClip } from './clips.mjs';
import { WIN, H, clipToStage, cameraFor, CAPTION_TOP, CAPTION_BOTTOM } from './stage.mjs';
import { simulateFollow, lerp } from './util.mjs';
import { planBeats, beatIntervals } from './integrations.mjs';

export const FPS = 60;
const NB = ' '; // narrow no-break space before French ? and !

export const CAPTIONS = {
  install: 'Installé en une commande.',
  waiting: 'Tes tickets Notion, triés pour toi.',
  sync: 'PR mergée, Notion suit. Tu clos après vérif en prod : rappel demain.',
  search: 'Tout, en une recherche.',
  fix: 'Il lit le ticket dans Notion, trouve la cause, tu valides.',
  verify: 'Il vérifie son travail dans son propre navigateur.',
  ci: `CI rouge, revue du bot${NB}? Il corrige jusqu’au vert.`,
  pilot: 'Tu donnes l’intention. Il fait le plan, tu valides.',
};

const CUTS = {
  full: { intro: 3.0, install: 6.0, outro: 4.2, scenes: ['waiting', 'sync', 'fix', 'verify', 'ci', 'pilot'], target: 115 },
  '30': { intro: 2.0, install: 3.4, outro: 3.4, scenes: ['sync', 'fix', 'ci'], target: 30 },
};

// Overlaps between consecutive scenes (seconds both play).
const OV = { introInstall: 0.55, installApp: 1.0, appApp: 0.6, appOutro: 1.0 };

// Clip-time stretches that must play at 1x: focus holds, keys, clicks and cursor moves (each padded), the first
// moments and the payoff at the end. Only the clip's dead stretches outside them may be sped up.
function eventIntervals(clip, { head = true } = {}) {
  const pad = 0.8;
  const iv = [[clip.duration - 3.4, clip.duration]];
  if (head) iv.push([0, 0.8]);
  for (const f of clip.focus) iv.push([f.t - pad, f.t + (f.hold ?? 1.6) + pad]);
  for (const k of clip.keys) iv.push([k.t - pad, k.t + pad]);
  for (const b of beatIntervals(clip)) iv.push(b);
  const pts = clip.cursor;
  for (let i = 1; i < pts.length; i++) {
    if (pts[i].down && !pts[i - 1].down) iv.push([pts[i].t - pad, pts[i].t + pad]);
    const moved = Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y);
    if (moved > 2) iv.push([pts[i - 1].t - 0.3, pts[i].t + 0.3]);
  }
  iv.sort((x, y) => x[0] - y[0]);
  const merged = [];
  for (const [a, b] of iv) {
    const last = merged[merged.length - 1];
    if (last && a <= last[1]) last[1] = Math.max(last[1], b);
    else merged.push([a, b]);
  }
  return merged;
}

// Output frame -> clip time, with dead stretches (pure waiting, Demo.swift idle) ramped up to `idle`x and eased back
// to 1x before each event: text the viewer reads never plays fast.
function remap(clip, inT, outT, idle, events) {
  const dead = clip.dead ?? [];
  const inEvent = (c) => events.some(([a, b]) => c >= a && c <= b) || !dead.some(([a, b]) => c >= a && c <= b);
  const clipT = [];
  const speed = [];
  let c = inT;
  let s = 1;
  const k = 1 - Math.exp(-7 / FPS);
  while (c < outT && clipT.length < 600 * FPS) {
    clipT.push(c);
    speed.push(s);
    const target = idle > 1 && !inEvent(c) && !inEvent(c + s * 0.35) ? idle : 1;
    s += (target - s) * k;
    c += s / FPS;
  }
  return { clipT, speed, dur: clipT.length / FPS };
}

function measure(events, inT, outT) {
  let e = 0;
  for (const [a, b] of events) e += Math.max(0, Math.min(b, outT) - Math.max(a, inT));
  return { e, i: outT - inT - e };
}

// The clip a scene plays and how fast: whole clip, idle stretches sped up (max `maxIdle`x) to approach the budget;
// only if that is not enough (the short cut) does the start get trimmed, never the payoff at the end.
function planClip(clip, budget, maxIdle) {
  const events = eventIntervals(clip);
  let inT = 0;
  const outT = clip.duration;
  for (;;) {
    const { e, i } = measure(events, inT, outT);
    let idle = budget > e + 0.5 ? i / (budget - e) : maxIdle;
    idle = Math.min(maxIdle, idle);
    if (idle < 1.25) idle = 1;
    const plan = remap(clip, inT, outT, idle, events);
    if (plan.dur <= budget * 1.12 || maxIdle < 5 || inT > outT - budget) return { ...plan, inT, outT, idle };
    inT += 0.25;
  }
}

// Music edits per track (the file's name) and cut, in bars of the track's grid. The window opens on bar `hitBar`
// after `openBars` of lead-in (intro and install); app scenes fill `appBars` (auto: each scene's paced length, rounded
// up to bars), then the outro plays `outroBars`, the last one fading out. With `tailBar` the edit jumps there for the
// outro (1 bar equal power crossfade); with `outroBar` the track plays on and the app bars end there (hitBar follows);
// when the cut is longer than the track allows, it loops back once in the steady body (`loopTo`, a bar crossfade).
// `bars`, `from`, `out` and `captions` tailor scenes: their bar count, where their clip starts (a key or mark, minus
// `before` s), where it ends (clip s after the start of that window), their caption.
const SHORT_30 = {
  bars160: { sync: 5, fix: 5, ci: 4 },
  bars105: { sync: 3, fix: 3, ci: 3 },
  // sync: the merge and Notion following; fix and ci: their ends (the clip's start trimmed to fit), payoff included.
  from: { sync: { mark: 'pr-106', before: 1.4 } },
  out: { sync: 8.4 },
  captions: { sync: 'PR mergée, Notion synchronisé.', fix: 'Il corrige, teste, tu valides.', ci: 'Revue du bot traitée, CI verte.' },
};
const TRACKS = {
  EscapeVelocity: {
    credit: 'Musique : Escape Velocity, Scott Buckley (CC BY 4.0)',
    full: { openBars: 5, hitBar: 64, appBars: 'auto', outroBars: 4, tailBar: 151 },
    '30': { openBars: 3, hitBar: 107, appBars: 14, outroBars: 3, tailBar: 151, ...SHORT_30, bars: SHORT_30.bars160 },
  },
  sb_indevelopment: {
    credit: 'Musique : In Development, Scott Buckley (CC BY 4.0)',
    full: { openBars: 2, appBars: 57, outroBars: 4, outroBar: 47, loopTo: 17 },
    '30': { openBars: 2, hitBar: 9, appBars: 9, outroBars: 2, tailBar: 48, ...SHORT_30, bars: SHORT_30.bars105 },
  },
};
const trackOf = (grid) => {
  const name = grid.file.split('/').pop().replace(/\.[^.]+$/, '');
  const t = TRACKS[name];
  if (!t) throw new Error(`no music profile for ${name}: add it to TRACKS (timeline.mjs)`);
  return t;
};

export function buildTimeline(cutName, clipsDir, { grid = null } = {}) {
  const cut = CUTS[cutName];
  if (!cut) throw new Error(`unknown cut ${cutName}`);
  const clips = cut.scenes.map((s) => loadClip(clipsDir, s));
  const n = clips.length;
  const maxIdle = 2;
  if (grid) return buildOnBars(cutName, cut, clips, grid, maxIdle);
  const fixed = cut.intro + cut.install + cut.outro - OV.introInstall - OV.installApp - OV.appOutro - OV.appApp * (n - 1);
  const budget = (cut.target - fixed) / n;

  const scenes = [];
  let t = 0;
  scenes.push({ kind: 'intro', start: 0, dur: cut.intro, short: cutName !== 'full' });
  t = cut.intro - OV.introInstall;
  scenes.push({ kind: 'install', start: t, dur: cut.install, caption: CAPTIONS.install });
  t += cut.install - OV.installApp;
  clips.forEach((clip, i) => {
    const plan = planClip(clip, budget, maxIdle);
    const { dur } = plan;
    const scene = { kind: 'app', name: clip.name, clip, start: t, dur, ...plan, caption: CAPTIONS[clip.name], index: i };
    scene.ovIn = i === 0 ? OV.installApp : OV.appApp;
    scene.ovOut = i === n - 1 ? OV.appOutro : OV.appApp;
    prepareApp(scene);
    scenes.push(scene);
    t += dur - (i === n - 1 ? OV.appOutro : OV.appApp);
  });
  scenes.push({ kind: 'outro', start: t, dur: cut.outro });
  const total = t + cut.outro;
  return { cut: cutName, scenes, total, frames: Math.round(total * FPS) };
}

// The bar locked layout: video time 0 is a downbeat; every app scene starts on a bar line, the window opens on the
// big section's first downbeat and the outro starts on the tail's. Clip speeds are fitted to the bars, not the reverse.
function buildOnBars(cutName, cut, allClips, grid, maxIdle) {
  const track = trackOf(grid);
  const m = track[cutName];
  // A clip may start late (`from`) and end early (`out`) in a cut: it plays as if it were that window.
  const clips = allClips.map((c) => {
    const f = m.from?.[c.name];
    let start = 0;
    if (f) {
      const hit = f.key ? c.keys.find((k) => k.text === f.key) : c.marks.find((x) => x.name === f.mark);
      if (hit) start = Math.max(0, hit.t - (f.before ?? 0));
    }
    const end = m.out?.[c.name] != null ? Math.min(c.duration, start + m.out[c.name]) : c.duration;
    return { ...c, from: start, duration: end };
  });
  const bar = grid.barLen;
  const beat = grid.beat;
  const at = (bars) => Math.round(bars * bar * FPS) / FPS; // bar line in video time, on a frame
  const n = clips.length;
  const open = at(m.openBars);
  // The terminal comes in on a bar line too (2 bars in, 1 in the short cut); the intro leaves over that overlap.
  const installStart = at(cutName === 'full' ? 2 : 1);
  const intro = installStart + OV.introInstall;
  const scenes = [{ kind: 'intro', start: 0, dur: intro, short: cutName !== 'full' }];
  scenes.push({ kind: 'install', start: installStart, dur: open - installStart + OV.installApp, caption: CAPTIONS.install });

  // Bars per scene: from each clip's natural length (1x) and shortest (max idle speed), summing to appBars.
  // The short cut starts each clip just before its first action instead of on its opening still.
  const short = cutName !== 'full';
  const info = clips.map((clip, i) => {
    const ovOut = i === n - 1 ? OV.appOutro : OV.appApp;
    const events = eventIntervals(clip, { head: !short });
    const acts = [...clip.focus.map((f) => f.t), ...clip.keys.map((k) => k.t), ...clip.cursor.filter((c) => c.down).map((c) => c.t)];
    const inT = clip.from || (short && acts.length ? Math.max(0, Math.min(...acts) - 0.5) : 0);
    const natural = remap(clip, inT, clip.duration, 1, events).dur - ovOut;
    const shortest = remap(clip, inT, clip.duration, maxIdle, events).dur - ovOut;
    return { clip, ovOut, events, inT, natural, shortest, bars: Math.max(1, Math.round(natural / bar)) };
  });
  const minBars = (x) => Math.max(1, Math.ceil(x.shortest / bar - 0.15));
  info.forEach((x) => (x.bars = Math.max(minBars(x), x.bars)));
  // Auto: every scene at its paced length (dead time at 2x), rounded up to bars; capped by the track's room.
  const room = m.loopTo != null ? Infinity : m.outroBar != null ? m.outroBar - m.openBars : m.tailBar - m.hitBar;
  const appBars = m.appBars === 'auto' ? Math.min(room, info.reduce((a, x) => a + minBars(x), 0)) : m.appBars;
  // Played through to `outroBar`: the track starts that many bars before it, or at its first bar with a loop back of
  // the bars missing, from `loopTo` + those bars back to `loopTo`.
  const back = m.outroBar != null ? Math.max(0, m.openBars + appBars - m.outroBar) : 0;
  const hitBar = m.outroBar != null ? (back ? m.openBars : m.outroBar - appBars) : m.hitBar;
  let total = info.reduce((a, x) => a + x.bars, 0);
  while (total > appBars) {
    const cands = info.filter((x) => x.bars > minBars(x));
    const pool = cands.length ? cands : info.filter((x) => x.bars > 1);
    if (!pool.length) break;
    pool.sort((a, b) => b.bars * bar - b.shortest - (a.bars * bar - a.shortest));
    pool[0].bars--;
    total--;
  }
  while (total < appBars) {
    info.sort((a, b) => b.natural - b.bars * bar - (a.natural - a.bars * bar));
    info[0].bars++;
    total++;
  }
  info.sort((a, b) => clips.indexOf(a.clip) - clips.indexOf(b.clip));
  if (m.bars) info.forEach((x) => (x.bars = m.bars[x.clip.name] ?? x.bars));

  let barIndex = m.openBars;
  info.forEach((x, i) => {
    const start = at(barIndex);
    const next = at(barIndex + x.bars);
    const target = next - start + x.ovOut;
    const plan = fitClip(x.clip, target, maxIdle, x.events, short && !x.clip.from, x.inT);
    const scene = { kind: 'app', name: x.clip.name, clip: x.clip, start, dur: target, ...plan, caption: m.captions?.[x.clip.name] ?? CAPTIONS[x.clip.name], index: i, bars: x.bars };
    scene.dur = target;
    scene.ovIn = i === 0 ? OV.installApp : OV.appApp;
    scene.ovOut = x.ovOut;
    scene.beatAt = (lt) => snapBeat(start + lt, beat, bar) - start;
    scene.beat = beat;
    scene.bar = bar;
    prepareApp(scene);
    scenes.push(scene);
    barIndex += x.bars;
  });
  const outroStart = at(barIndex);
  const end = at(barIndex + m.outroBars);
  scenes.push({ kind: 'outro', start: outroStart, dur: end - outroStart });
  const trackBar = (n) => grid.bar0 + n * bar;
  const music = {
    grid,
    start: trackBar(hitBar - m.openBars), // track time at video 0
    jumpAt: outroStart, // video time where the tail starts (crossfade over the bar before)
    tail: m.tailBar != null ? trackBar(m.tailBar) : null,
    end,
    bar,
    credit: track.credit,
    loop: back ? { at: at(m.loopTo + back - (hitBar - m.openBars)), back: back * bar } : null,
  };
  return { cut: cutName, scenes, total: end, frames: Math.round(end * FPS), music };
}

// Speeds a clip so it lasts exactly `target` seconds: the idle speed is searched; a short remainder holds the last
// frame. The short cut may also start the clip later when even the top speed is too long.
function fitClip(clip, target, maxIdle, events, mayTrim, inT = 0) {
  let plan;
  for (;;) {
    let lo = 1;
    let hi = maxIdle;
    plan = remap(clip, inT, clip.duration, 1, events);
    if (plan.dur > target) {
      for (let k = 0; k < 24; k++) {
        const mid = (lo + hi) / 2;
        const p = remap(clip, inT, clip.duration, mid, events);
        if (p.dur > target) lo = mid;
        else {
          hi = mid;
          plan = { ...p, idle: mid };
        }
      }
      if (plan.dur > target) plan = { ...remap(clip, inT, clip.duration, maxIdle, events), idle: maxIdle };
    }
    if (plan.dur <= target + 0.5 / FPS || !mayTrim || inT > clip.duration - target) break;
    inT += 0.25;
  }
  const frames = Math.round(target * FPS);
  const clipT = plan.clipT.slice(0, frames);
  const speed = plan.speed.slice(0, frames);
  while (clipT.length < frames) {
    clipT.push(clipT[clipT.length - 1]);
    speed.push(1);
  }
  return { clipT, speed, inT, outT: clip.duration, idle: plan.idle ?? 1 };
}

// Nearest beat, or the bar line when one is within 0.2 s (video time 0 is a downbeat).
function snapBeat(t, beat, bar) {
  const b = Math.round(t / bar) * bar;
  if (Math.abs(b - t) <= 0.2) return b;
  return Math.round(t / beat) * beat;
}

// Precomputes, in output time, the camera (center x, y, log zoom, caption at the bottom 0..1) and the smoothed cursor.
function prepareApp(scene) {
  const { clip, dur, clipT } = scene;
  const n = clipT.length;
  const clipAt = (lt) => {
    const f = Math.min(n - 1, Math.max(0, lt * FPS));
    const i = Math.floor(f);
    return lerp(clipT[i], clipT[Math.min(n - 1, i + 1)], f - i);
  };
  // Clip time -> output time (first output frame at or past it).
  const toOut = (c) => {
    let lo = 0;
    let hi = n - 1;
    if (c <= clipT[0]) return c - clipT[0];
    if (c >= clipT[hi]) return hi / FPS + (c - clipT[hi]);
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (clipT[mid] < c) lo = mid + 1;
      else hi = mid;
    }
    return lo / FPS;
  };
  scene.clipAt = clipAt;
  scene.toOut = toOut;
  // With music: camera moves start on a beat (a bar line when close), within 0.3 s of where the clip wants them;
  // key pops and click ripples land on a beat when one is within 80 ms.
  const LEAD = 0.32;
  const near = (t, limit) => {
    if (!scene.beatAt) return t;
    const s = scene.beatAt(t);
    return Math.abs(s - t) <= limit ? s : t;
  };
  const moveOn = (t) => near(t - LEAD, 0.3) + LEAD;
  const popOn = (t) => near(t, 0.08);
  const overview = cameraFor(null);
  const focus = clip.focus.map((f) => {
    const cam = cameraFor(rectToStage(clip, f));
    return { ...f, t0: moveOn(toOut(f.t)), t1: moveOn(toOut(f.t + (f.hold ?? 1.6))), cam, bottom: cam.z > 1.06 && captionBelow(rectToStage(clip, f), cam) };
  });
  scene.focus = focus;
  const target = (lt) => {
    const f = focus.find((x) => lt >= x.t0 && lt < x.t1);
    // Between focus rects the camera drifts in very slowly, so a calm stretch still breathes.
    const c = f ? f.cam : { ...overview, z: 1 + 0.035 * Math.min(1, Math.max(0, lt / dur)) };
    return [c.x, c.y, Math.log(c.z), f && f.bottom ? 1 : 0];
  };
  // Slow and gentle: a zoom in or out takes about a bar.
  scene.camera = simulateFollow(target, dur, FPS, { omega: 3.0, lead: LEAD });

  const pts = clip.cursor;
  if (pts.length) {
    const at = (lt) => {
      const ct = clipAt(lt);
      let i = 0;
      while (i < pts.length - 1 && pts[i + 1].t <= ct) i++;
      const a = pts[i];
      const b = pts[Math.min(pts.length - 1, i + 1)];
      const k = b.t > a.t ? Math.min(1, Math.max(0, (ct - a.t) / (b.t - a.t))) : 0;
      const p = clipToStage(clip, lerp(a.x, b.x, k), lerp(a.y, b.y, k));
      return [p.x, p.y];
    };
    scene.cursor = simulateFollow(at, dur, FPS, { omega: 24, lead: 0.06 });
    scene.clicks = [];
    for (let i = 0; i < pts.length; i++) {
      if (pts[i].down && (i === 0 || !pts[i - 1].down)) {
        const p = clipToStage(clip, pts[i].x, pts[i].y);
        scene.clicks.push({ t: popOn(toOut(pts[i].t)), x: p.x, y: p.y });
      }
    }
    scene.cursorSpan = [toOut(pts[0].t), toOut(pts[pts.length - 1].t)];
  }
  scene.keys = clip.keys.map((k) => ({ ...k, t: popOn(toOut(k.t)) })).filter((k) => k.t > -0.2 && k.t < dur);
  // Notion and GitHub beside the window: callouts and cards, on the music's beats.
  scene.beats = planBeats(scene, scene.beat ?? null).filter((b) => b.t > -0.2 && b.t < dur);
}

// Whether the caption goes in the bottom band when the camera frames this rect: wherever it covers less of it.
function captionBelow(r, cam) {
  const y0 = (r.y - cam.y) * cam.z + H / 2;
  const y1 = (r.y + r.h - cam.y) * cam.z + H / 2;
  const cover = (a, b) => Math.max(0, Math.min(b, y1) - Math.max(a, y0));
  return cover(CAPTION_BOTTOM - 50, H) <= cover(0, CAPTION_TOP + 50);
}

function rectToStage(clip, f) {
  const a = clipToStage(clip, f.x, f.y);
  const b = clipToStage(clip, f.x + f.w, f.y + f.h);
  return { x: a.x, y: a.y, w: b.x - a.x, h: b.y - a.y };
}

export { WIN };
