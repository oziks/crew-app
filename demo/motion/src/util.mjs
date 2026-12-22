// Easing, springs and small math helpers. Everything is a pure function of time so any frame renders alone.

export const clamp = (v, a = 0, b = 1) => Math.min(b, Math.max(a, v));
export const lerp = (a, b, t) => a + (b - a) * t;
export const inv = (a, b, v) => clamp((v - a) / (b - a));
export const smooth = (t) => {
  t = clamp(t);
  return t * t * (3 - 2 * t);
};
export const easeOutCubic = (t) => 1 - Math.pow(1 - clamp(t), 3);
export const easeInCubic = (t) => Math.pow(clamp(t), 3);
export const easeInOutCubic = (t) => {
  t = clamp(t);
  return t < 0.5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2;
};
export const easeOutExpo = (t) => (t >= 1 ? 1 : 1 - Math.pow(2, -10 * clamp(t)));
export const easeInOutQuint = (t) => {
  t = clamp(t);
  return t < 0.5 ? 16 * t ** 5 : 1 - Math.pow(-2 * t + 2, 5) / 2;
};

// Closed form of an under-damped spring from 0 to 1 (zeta < 1 overshoots a little), for pop-ins.
export function spring(t, { omega = 14, zeta = 0.72 } = {}) {
  if (t <= 0) return 0;
  if (zeta >= 1) return 1 - (1 + omega * t) * Math.exp(-omega * t);
  const wd = omega * Math.sqrt(1 - zeta * zeta);
  return 1 - Math.exp(-zeta * omega * t) * (Math.cos(wd * t) + ((zeta * omega) / wd) * Math.sin(wd * t));
}

// Deterministic pseudo random in [0, 1) from an integer seed.
export function rand(seed) {
  let x = Math.imul(seed ^ 0x9e3779b9, 0x85ebca6b);
  x ^= x >>> 13;
  x = Math.imul(x, 0xc2b2ae35);
  x ^= x >>> 16;
  return (x >>> 0) / 4294967296;
}

// Critically damped follower, cascaded twice for an S shaped start: simulated at a fixed step from the scene start so
// every worker computes exactly the same path. target(t) returns an array of channels.
export function simulateFollow(target, duration, fps, { omega = 7, lead = 0, sub = 10 } = {}) {
  const dt = 1 / (fps * sub);
  const n = Math.ceil(duration * fps) + 2;
  const first = target(lead);
  const s1 = { x: [...first], v: first.map(() => 0) };
  const s2 = { x: [...first], v: first.map(() => 0) };
  const out = [];
  const step = (s, goal) => {
    for (let c = 0; c < goal.length; c++) {
      const a = omega * omega * (goal[c] - s.x[c]) - 2 * omega * s.v[c];
      s.v[c] += a * dt;
      s.x[c] += s.v[c] * dt;
    }
  };
  for (let f = 0; f < n; f++) {
    out.push([...s2.x]);
    for (let k = 0; k < sub; k++) {
      const t = (f + k / sub) / fps;
      const goal = target(t + lead);
      step(s1, goal);
      step(s2, s1.x);
    }
  }
  return out;
}

export function sample(arr, t, fps) {
  const f = clamp(t * fps, 0, arr.length - 1);
  const i = Math.floor(f);
  const j = Math.min(arr.length - 1, i + 1);
  const k = f - i;
  return arr[i].map((v, c) => lerp(v, arr[j][c], k));
}

export function roundRect(ctx, x, y, w, h, r) {
  r = Math.min(r, w / 2, h / 2);
  ctx.beginPath();
  ctx.moveTo(x + r, y);
  ctx.arcTo(x + w, y, x + w, y + h, r);
  ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r);
  ctx.arcTo(x, y, x + w, y, r);
  ctx.closePath();
}
