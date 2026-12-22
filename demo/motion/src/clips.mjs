// Clip loading: the JSON sidecar (cursor, focus, keys, marks) and a sequential RGBA frame reader over ffmpeg.
import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

export function loadClip(dir, name) {
  const json = path.join(dir, `${name}.json`);
  const mp4 = path.join(dir, `${name}.mp4`);
  if (!fs.existsSync(json) || !fs.existsSync(mp4)) throw new Error(`missing clip ${name} in ${dir}`);
  const meta = JSON.parse(fs.readFileSync(json, 'utf8'));
  return {
    name,
    file: mp4,
    width: meta.width,
    height: meta.height,
    fps: meta.fps || 60,
    duration: meta.duration,
    cursor: (meta.cursor || []).slice().sort((a, b) => a.t - b.t),
    focus: (meta.focus || []).slice().sort((a, b) => a.t - b.t),
    keys: (meta.keys || []).slice().sort((a, b) => a.t - b.t),
    marks: (meta.marks || []).slice().sort((a, b) => a.t - b.t), // named rects the compositor points at (integrations.mjs)
    tracks: (meta.tracks || []).slice().sort((a, b) => a.t - b.t), // the same targets every 0.2 s, as they move
    dead: meta.dead || [], // [t0, t1] stretches of pure waiting, the only ones that may be sped up
  };
}

// Reads frames in order; a backward or far forward jump restarts ffmpeg at the right time.
export class FrameSource {
  constructor(clip) {
    this.clip = clip;
    this.size = clip.width * clip.height * 4;
    this.proc = null;
    this.next = -1;
    this.last = null;
    this.lastIndex = -1;
  }

  start(index) {
    this.close();
    const t = index / this.clip.fps;
    const proc = spawn('ffmpeg', ['-v', 'error', '-ss', t.toFixed(4), '-i', this.clip.file, '-f', 'rawvideo', '-pix_fmt', 'rgba', '-'], {
      stdio: ['ignore', 'pipe', 'ignore'], // killed on every seek, so its broken pipe noise is dropped
    });
    this.proc = proc;
    this.chunks = [];
    this.have = 0;
    this.ended = false;
    this.waiter = null;
    proc.stdout.on('data', (d) => {
      this.chunks.push(d);
      this.have += d.length;
      if (this.have > this.size * 3) proc.stdout.pause();
      this.wake();
    });
    proc.stdout.on('end', () => {
      this.ended = true;
      this.wake();
    });
    this.next = index;
  }

  wake() {
    const w = this.waiter;
    this.waiter = null;
    if (w) w();
  }

  async readOne() {
    while (this.have < this.size && !this.ended) {
      this.proc.stdout.resume();
      await new Promise((r) => (this.waiter = r));
    }
    if (this.have < this.size) return null;
    const all = this.chunks.length === 1 ? this.chunks[0] : Buffer.concat(this.chunks);
    const frame = Buffer.from(all.subarray(0, this.size));
    const rest = all.subarray(this.size);
    this.chunks = rest.length ? [rest] : [];
    this.have = rest.length;
    if (this.have < this.size * 3) this.proc.stdout.resume();
    this.next++;
    return frame;
  }

  // Frame at clip time t (seconds), clamped to the clip.
  async frameAt(t) {
    const max = Math.max(0, Math.round(this.clip.duration * this.clip.fps) - 1);
    const index = Math.min(max, Math.max(0, Math.round(t * this.clip.fps)));
    if (index === this.lastIndex) return this.last;
    if (!this.proc || index < this.next || index > this.next + 90) this.start(index);
    let frame = null;
    while (this.next <= index) {
      const f = await this.readOne();
      if (!f) break;
      frame = f;
    }
    if (frame) {
      this.last = frame;
      this.lastIndex = index;
    }
    return this.last;
  }

  close() {
    if (this.proc) {
      this.proc.stdout.destroy();
      this.proc.kill('SIGKILL');
      this.proc = null;
    }
  }
}
