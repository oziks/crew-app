// Composes one frame of a cut at global time t.
import { createCanvas, ImageData } from '@napi-rs/canvas';
import { FrameSource } from './clips.mjs';
import { FPS } from './timeline.mjs';
import {
  W, H, WIN, WIN_R, OVERVIEW, registerFonts, makeBackground, makeShadow, loadIcon, applyCamera, toScreen, drawTilted,
  drawCursor, drawRipple, drawKeycaps, drawCaption, T, CAPTION_BOTTOM, INK,
} from './stage.mjs';
import { makeBrand, drawIntro, drawOutro } from './brand.mjs';
import { drawBeats } from './integrations.mjs';
import { makeInstall, drawTerminal, drawDock, dockSlot, DOCK } from './install.mjs';
import { clamp, inv, lerp, sample, smooth, spring, easeInOutCubic, roundRect } from './util.mjs';

export class Renderer {
  constructor(timeline) {
    this.tl = timeline;
  }

  async init() {
    registerFonts();
    this.canvas = createCanvas(W, H);
    this.ctx = this.canvas.getContext('2d');
    this.bg = makeBackground();
    this.winShadow = makeShadow(WIN.w, WIN.h, WIN_R);
    this.icon = await loadIcon();
    this.brand = makeBrand(this.icon);
    this.install = makeInstall();
    this.winCanvas = createCanvas(WIN.w, WIN.h); // the window composed offscreen, for tilted poses
    this.sources = new Map();
    this.layers = new Map();
    this.byKind = (k) => this.tl.scenes.filter((s) => s.kind === k);
    this.apps = this.byKind('app');
  }

  close() {
    for (const s of this.sources.values()) s.close();
  }

  // The clip frame of an app scene at its local time, as a canvas.
  async clipLayer(scene, lt) {
    let src = this.sources.get(scene.name);
    if (!src) {
      src = new FrameSource(scene.clip);
      this.sources.set(scene.name, src);
      this.layers.set(scene.name, { canvas: createCanvas(scene.clip.width, scene.clip.height), index: -1 });
    }
    const layer = this.layers.get(scene.name);
    const f = clamp(Math.round(lt * FPS), 0, scene.clipT.length - 1);
    if (f === layer.index) return layer.canvas;
    const fps = scene.clip.fps;
    const i1 = Math.round(scene.clipT[f] * fps);
    const i0 = f > 0 ? Math.round(scene.clipT[f - 1] * fps) + 1 : i1;
    // Sped up stretches: average up to three of the source frames this output frame covers (a light motion blur).
    const picks = i1 - i0 >= 1 ? [...new Set([i0, Math.round((i0 + i1) / 2), i1])] : [i1];
    const bufs = [];
    for (const i of picks) {
      const b = await src.frameAt(i / fps);
      if (b) bufs.push(b);
    }
    if (bufs.length) {
      let out = bufs[bufs.length - 1];
      if (bufs.length > 1) {
        out = Buffer.allocUnsafe(out.length);
        const m = bufs.length;
        for (let p = 0; p < out.length; p++) {
          let sum = 0;
          for (let q = 0; q < m; q++) sum += bufs[q][p];
          out[p] = (sum / m + 0.5) | 0;
        }
      }
      const data = new Uint8ClampedArray(out.buffer, out.byteOffset, out.length);
      layer.canvas.getContext('2d').putImageData(new ImageData(data, scene.clip.width, scene.clip.height), 0, 0);
    }
    layer.index = f;
    return layer.canvas;
  }

  cameraOf(scene, lt) {
    const [x, y, lz, below] = sample(scene.camera, clamp(lt, 0, scene.dur), FPS);
    return { x, y, z: Math.exp(lz), below };
  }

  async render(frame) {
    const t = frame / FPS;
    const ctx = this.ctx;
    const { scenes } = this.tl;
    const intro = scenes[0];
    const install = scenes[1];
    const outro = scenes[scenes.length - 1];
    const firstApp = this.apps[0];
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1;
    ctx.imageSmoothingEnabled = true;
    ctx.imageSmoothingQuality = 'high';

    // Active app scenes (two during a crossfade) and the blended camera.
    const active = this.apps.filter((s) => t >= s.start && t < s.start + s.dur);
    let cam = { ...OVERVIEW };
    let mix = 0; // weight of the incoming scene during a crossfade
    if (active.length === 2) {
      const [a, b] = active;
      mix = easeInOutCubic(inv(b.start + 0.1, b.start + b.ovIn - 0.1, t));
      const ca = this.cameraOf(a, t - a.start);
      const cb = this.cameraOf(b, t - b.start);
      cam = { x: lerp(ca.x, cb.x, mix), y: lerp(ca.y, cb.y, mix), z: Math.exp(lerp(Math.log(ca.z), Math.log(cb.z), mix)), below: lerp(ca.below, cb.below, mix) };
    } else if (active.length === 1) {
      cam = this.cameraOf(active[0], t - active[0].start);
    }

    // Background, with a touch of parallax when the camera zooms.
    const bz = 1 + (cam.z - 1) * 0.12;
    ctx.drawImage(this.bg, (W - W * bz) / 2 + (W / 2 - cam.x) * 0.05, (H - H * bz) / 2 + (H / 2 - cam.y) * 0.05, W * bz, H * bz);

    if (t < intro.dur) drawIntro(ctx, this.brand, t, intro.dur);

    // Install: terminal under the window, dock over it; both leave as the app opens.
    const it = t - install.start;
    const appT = t - firstApp.start; // time since the window started opening
    const launch = clamp(appT / firstApp.ovIn);
    let dockPos = null;
    if (it >= 0 && it < install.dur) {
      drawTerminal(ctx, this.install, it, install.dur, smooth(inv(0, 0.45, appT)));
    }

    // The window: opening from the dock icon, resting under the camera, or receding into the outro.
    if (active.length) {
      let pose = null;
      if (appT < firstApp.ovIn + 0.9) {
        const p = spring(appT, { omega: 6.2, zeta: 0.92 });
        const slot = dockSlot(DOCK.slots - 1);
        dockPos = { x: slot.cx, y: slot.cy };
        pose = { k: p, from: dockPos, fromScale: 0.05, rx: 0.5 * (1 - clamp(p)), alpha: clamp(appT / 0.18) };
      }
      const ot = t - outro.start;
      if (ot > 0) {
        const e = easeInOutCubic(clamp(ot / 1.15));
        pose = { k: 1 - e, from: { x: W / 2, y: 430 }, fromScale: 0.62, rx: 0.5 * e, alpha: 1 - smooth(inv(0.45, 1.05, ot)) };
      }
      await this.drawWindow(ctx, active, mix, t, cam, pose);
      if (!pose || pose.k > 0.985) {
        // Notion and GitHub cards and callouts, over the window, under the pointer.
        active.forEach((s, i) => drawBeats(ctx, s, t - s.start, cam, active.length === 2 ? (i === 1 ? mix : 1 - mix) : 1));
        this.drawPointer(ctx, active, mix, t, cam);
      }
    }

    if (it >= 0 && it < install.dur + 0.5) drawDock(ctx, this.icon, it, install.dur, smooth(inv(0.35, 1, launch)));

    // Captions: install, then one per app scene. Zoomed in, the caption moves to the bottom band on a pill (or stays
    // on top, backed, when the framed rect sits low), so it never covers what the camera frames.
    const backing = smooth(inv(1.04, 1.22, cam.z));
    const below = smooth(clamp(cam.below ?? 0)) * backing; // only once the camera has actually zoomed
    drawCaption(ctx, install.caption, t, install.start + 0.45, firstApp.start + 0.05);
    for (const s of this.apps) {
      const tIn = s.start + s.ovIn * 0.5 + 0.1;
      const tOut = s.start + s.dur - s.ovOut * 0.5 - 0.3;
      // Staggered: the top one is gone before the bottom one shows, never two pills at once.
      drawCaption(ctx, s.caption, t, tIn, tOut, { backing, alpha: 1 - smooth(inv(0, 0.45, below)) });
      drawCaption(ctx, s.caption, t, tIn, tOut, { y: CAPTION_BOTTOM + 12 * (1 - below), backing: 1, alpha: smooth(inv(0.5, 0.95, below)) });
    }
    for (const s of active) this.drawSpeed(ctx, s, t - s.start);
    // Keycaps of the scene(s) on screen.
    for (const s of active) drawKeycaps(ctx, s.keys, t - s.start);

    if (t >= outro.start) drawOutro(ctx, this.brand, t - outro.start, outro.dur, this.tl.music?.credit ?? null);
    return this.canvas;
  }

  // Draws the window content (one clip, or two crossfading) into ctx under a transform set by the caller.
  async paintContent(g, active, mix, t) {
    for (let i = 0; i < active.length; i++) {
      const s = active[i];
      const layer = await this.clipLayer(s, t - s.start);
      const a = active.length === 2 && i === 1 ? mix : 1;
      if (a <= 0) continue;
      g.save();
      g.globalAlpha *= a;
      if (active.length === 2 && i === 1) {
        const sc = 1 + 0.012 * (1 - mix);
        g.translate(WIN.x + WIN.w / 2, WIN.y + WIN.h / 2);
        g.scale(sc, sc);
        g.translate(-(WIN.x + WIN.w / 2), -(WIN.y + WIN.h / 2));
      }
      g.drawImage(layer, WIN.x, WIN.y, WIN.w, WIN.h);
      g.restore();
    }
  }

  async drawWindow(ctx, active, mix, t, cam, pose) {
    const sh = this.winShadow;
    if (!pose) {
      ctx.save();
      applyCamera(ctx, cam);
      ctx.drawImage(sh.canvas, WIN.x - sh.pad, WIN.y - sh.pad);
      ctx.save();
      roundRect(ctx, WIN.x, WIN.y, WIN.w, WIN.h, WIN_R);
      ctx.clip();
      ctx.fillStyle = T.winFill;
      ctx.fillRect(WIN.x, WIN.y, WIN.w, WIN.h);
      await this.paintContent(ctx, active, mix, t);
      ctx.restore();
      roundRect(ctx, WIN.x + 0.5, WIN.y + 0.5, WIN.w - 1, WIN.h - 1, WIN_R);
      ctx.lineWidth = 1;
      ctx.strokeStyle = T.rim;
      ctx.stroke();
      ctx.restore();
      return;
    }
    // Offscreen, then tilted in perspective.
    const g = this.winCanvas.getContext('2d');
    g.setTransform(1, 0, 0, 1, 0, 0);
    g.clearRect(0, 0, WIN.w, WIN.h);
    g.imageSmoothingQuality = 'high';
    g.save();
    roundRect(g, 0, 0, WIN.w, WIN.h, WIN_R);
    g.clip();
    g.fillStyle = T.winFill;
    g.fillRect(0, 0, WIN.w, WIN.h);
    g.translate(-WIN.x, -WIN.y);
    await this.paintContent(g, active, mix, t);
    g.restore();
    roundRect(g, 0.5, 0.5, WIN.w - 1, WIN.h - 1, WIN_R);
    g.strokeStyle = T.rim;
    g.stroke();

    const k = clamp(pose.k, 0, 1.2);
    const scale = lerp(pose.fromScale, 1, k);
    const home = { x: WIN.x + WIN.w / 2, y: WIN.y + WIN.h / 2 };
    const cx = lerp(pose.from.x, home.x, k);
    const cy = lerp(pose.from.y, home.y, k);
    const w = WIN.w * scale;
    const h = WIN.h * scale;
    ctx.save();
    ctx.globalAlpha = clamp(pose.alpha);
    const sw = sh.canvas.width * scale;
    const shh = sh.canvas.height * scale * Math.cos(pose.rx);
    ctx.drawImage(sh.canvas, cx - sw / 2, cy - shh / 2 + 20 * Math.sin(pose.rx), sw, shh);
    ctx.restore();
    drawTilted(ctx, this.winCanvas, cx, cy, w, h, pose.rx, { alpha: clamp(pose.alpha), strips: 180 });
  }

  // A small fast forward badge, bottom right, while a scene plays its idle stretch sped up.
  drawSpeed(ctx, s, lt) {
    if (!s.speed || s.idle <= 1) return;
    const f = clamp(Math.round(lt * FPS), 0, s.speed.length - 1);
    const a = smooth(inv(1.5, Math.max(1.6, s.idle * 0.8), s.speed[f])) * clamp((s.dur - lt) / 0.3);
    if (a <= 0.01) return;
    const label = `×${Math.round(s.idle)}`;
    ctx.save();
    ctx.globalAlpha = a;
    ctx.font = '600 22px Inter';
    const w = ctx.measureText(label).width + 58;
    const x = W - 48 - w;
    const y = H - 48 - 40;
    roundRect(ctx, x, y, w, 40, 20);
    ctx.fillStyle = T.pill;
    ctx.fill();
    ctx.lineWidth = 1;
    ctx.strokeStyle = T.pillRim;
    ctx.stroke();
    ctx.fillStyle = INK;
    for (let k = 0; k < 2; k++) {
      const tx = x + 16 + k * 10;
      ctx.beginPath();
      ctx.moveTo(tx, y + 13);
      ctx.lineTo(tx + 10, y + 20);
      ctx.lineTo(tx, y + 27);
      ctx.closePath();
      ctx.fill();
    }
    ctx.textBaseline = 'middle';
    ctx.fillText(label, x + 44, y + 21);
    ctx.restore();
  }

  drawPointer(ctx, active, mix, t, cam) {
    active.forEach((s, i) => {
      if (!s.cursor) return;
      const lt = t - s.start;
      const w = active.length === 2 ? (i === 1 ? smooth(inv(0.5, 1, mix)) : 1 - smooth(inv(0, 0.5, mix))) : 1;
      const [a, b] = s.cursorSpan;
      const vis = w * clamp((lt - a + 0.1) / 0.3) * (1 - clamp((lt - b - 0.4) / 0.3)) * clamp((s.dur - lt) / 0.25);
      if (vis <= 0) return;
      const [x, y] = sample(s.cursor, clamp(lt, 0, s.dur), FPS);
      const p = toScreen(cam, x, y);
      const scale = 1.12 * (0.86 + 0.3 * (cam.z - 1));
      for (const c of s.clicks) {
        const age = lt - c.t;
        if (age >= 0 && age < 0.6) {
          const q = toScreen(cam, c.x, c.y);
          ctx.save();
          ctx.globalAlpha = vis;
          drawRipple(ctx, q.x, q.y, age, scale);
          ctx.restore();
        }
      }
      // A short eased press around each click rather than the raw button state.
      const pressed = s.clicks.reduce((m, c) => Math.max(m, smooth(1 - Math.abs(lt - c.t - 0.04) / 0.14)), 0);
      drawCursor(ctx, p.x, p.y, scale, { alpha: vis, pressed });
    });
  }
}

