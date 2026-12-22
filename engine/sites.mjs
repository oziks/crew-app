// The sites the user opened to their agents' test browsers, beyond the local stack. Two things per host, both theirs:
// - a session: they log in themselves, once, in a visible Chrome window of its own (never their profile, never a password
//   typed by an agent); its storage state is kept in dir/sessions/<host>.json (mode 600) and every agent's browser
//   starts with it, until the site expires it.
// - autonomy: their "toujours" on an autonomy card; agents then click, type and run in pages of that exact host.
// Both listed in Réglages, each forgotten there.
import { chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { hostOf } from "./policy.mjs";

export const SCHEMA = `CREATE TABLE IF NOT EXISTS browser_sites (host TEXT PRIMARY KEY, autonomous INTEGER NOT NULL DEFAULT 0, at TEXT)`;

// A host as stored and compared: lower case, letters, digits, dots and dashes only (a file name too).
export const cleanHost = (h) => {
  const host = String(h ?? "").trim().toLowerCase().replace(/\.$/, "");
  return /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$/.test(host) ? host : null;
};

// The real visible window: the installed Chrome through Playwright, the package @playwright/mcp already brings.
const chrome = async () => {
  const req = createRequire(createRequire(import.meta.url).resolve("@playwright/mcp/package.json"));
  const { chromium } = req("playwright");
  return chromium.launch({ channel: "chrome", headless: false });
};

// A window's session without opening anything: its cookies, and the localStorage of the pages and frames already open.
// Playwright's storageState() opens a page per origin it knows to read its storage: in a visible window, a tab that
// takes the user's focus (Stripe's m.stripe.network, each time it was read).
export const readState = async (context) => {
  const cookies = await context.cookies();
  const byOrigin = new Map();
  for (const page of context.pages()) {
    for (const frame of page.frames?.() ?? [page.mainFrame?.() ?? page]) {
      try {
        const o = await frame.evaluate(() => (location.origin.startsWith("http")
          ? { origin: location.origin, localStorage: Object.keys(localStorage).map((name) => ({ name, value: localStorage.getItem(name) })) } : null));
        if (o && o.localStorage.length) byOrigin.set(o.origin, o);
      } catch { /* a frame going away, or one that refuses storage */ }
    }
  }
  return { cookies, origins: [...byOrigin.values()] };
};

// launch: () => a Playwright Browser (injected in tests). onClosed(host): the user closed the window themselves.
export const createSites = ({ db, dir, launch = chrome, onClosed = () => {}, every = 1500 }) => {
  db.exec(SCHEMA);
  const sessions = join(dir, "sessions");
  const file = (host) => {
    const h = cleanHost(host);
    if (!h) throw Object.assign(new Error(`bad host ${host}`), { status: 400 });
    return join(sessions, `${h}.json`);
  };
  const windows = new Map(); // host -> { browser, context, last, timer, closing }
  const logged = () => (existsSync(sessions) ? readdirSync(sessions).filter((f) => f.endsWith(".json")).map((f) => f.slice(0, -5)).filter(cleanHost) : []);
  const autonomous = () => db.prepare("SELECT host FROM browser_sites WHERE autonomous = 1").all().map((r) => r.host);

  const save = (host, state) => {
    mkdirSync(sessions, { recursive: true, mode: 0o700 });
    const f = file(host);
    writeFileSync(f, JSON.stringify(state), { mode: 0o600 });
    chmodSync(f, 0o600);
    return f;
  };

  const sites = {
    file,
    onClosed,
    // What the policy needs, read at each call: hosts with a session, hosts the user let agents act on.
    policy: () => ({ logged: new Set(logged()), autonomous: new Set(autonomous()) }),
    isAutonomous: (host) => Boolean(db.prepare("SELECT 1 FROM browser_sites WHERE host = ? AND autonomous = 1").get(cleanHost(host))),
    allow(host) {
      const h = cleanHost(host);
      if (!h) throw Object.assign(new Error(`bad host ${host}`), { status: 400 });
      db.prepare(`INSERT INTO browser_sites (host, autonomous, at) VALUES (?, 1, ?)
        ON CONFLICT(host) DO UPDATE SET autonomous = 1, at = excluded.at`).run(h, new Date().toISOString());
    },
    revoke: (host) => void db.prepare("DELETE FROM browser_sites WHERE host = ?").run(cleanHost(host)),
    forgetSession: (host) => rmSync(file(host), { force: true }),
    // Every known site, sessions and autonomy merged by host.
    list() {
      const rows = new Map();
      for (const h of logged()) rows.set(h, { host: h, session_at: statSync(file(h)).mtime.toISOString(), autonomous: false, autonomous_at: null });
      for (const r of db.prepare("SELECT host, at FROM browser_sites WHERE autonomous = 1").all()) {
        rows.set(r.host, { ...(rows.get(r.host) ?? { host: r.host, session_at: null }), autonomous: true, autonomous_at: r.at });
      }
      return [...rows.values()].sort((a, b) => a.host.localeCompare(b.host));
    },
    // The sessions an agent's browser starts with: every site's cookies and origins in one storage state.
    merged() {
      const out = { cookies: [], origins: [] };
      for (const h of logged()) {
        try {
          const s = JSON.parse(readFileSync(file(h), "utf8"));
          out.cookies.push(...(s.cookies ?? []));
          out.origins.push(...(s.origins ?? []));
        } catch { /* a broken file is a session to redo */ }
      }
      return out;
    },
    open: (host) => windows.has(cleanHost(host)),
    // A visible window on the login page, starting from the site's saved session if any. Its state is read every
    // moment: once the user closes the window it can no longer be asked, the last one read is kept.
    async login(url) {
      const host = hostOf(url);
      if (!cleanHost(host)) throw Object.assign(new Error(`login: an http(s) URL, not ${url}`), { status: 400 });
      if (windows.has(host)) return host;
      const browser = await launch();
      const known = existsSync(file(host)) ? file(host) : undefined;
      const context = await browser.newContext({ viewport: null, ...(known ? { storageState: known } : {}) });
      const page = await context.newPage();
      const w = { browser, context, last: null, timer: null, closing: false };
      windows.set(host, w);
      // The last state read, merged over the one before: a page left keeps its storage.
      const read = async () => {
        try {
          const now = await readState(context);
          const kept = new Map((w.last?.origins ?? []).map((o) => [o.origin, o]));
          for (const o of now.origins) kept.set(o.origin, o);
          w.last = { cookies: now.cookies, origins: [...kept.values()] };
        } catch { /* closing */ }
      };
      w.timer = setInterval(read, every);
      w.timer.unref?.();
      const gone = () => {
        if (w.closing || windows.get(host) !== w) return;
        sites.onClosed(host);
      };
      page.on?.("close", () => { if (!context.pages().length) gone(); });
      browser.on?.("disconnected", gone);
      await page.goto(url).catch(() => {}); // a slow site still leaves the window to the user
      await read();
      return host;
    },
    // The user is done (C'est fait, or the window closed): the state saved (save false: dropped), the window closed.
    async finish(host, { save: keep = true } = {}) {
      const h = cleanHost(host);
      const w = windows.get(h);
      if (!w) return null;
      w.closing = true;
      windows.delete(h);
      clearInterval(w.timer);
      let state = w.last;
      try {
        const now = await readState(w.context);
        const kept = new Map((w.last?.origins ?? []).map((o) => [o.origin, o]));
        for (const o of now.origins) kept.set(o.origin, o);
        state = { cookies: now.cookies, origins: [...kept.values()] };
      } catch { /* the window is gone: the last state read */ }
      await w.browser.close().catch(() => {});
      return keep && state ? save(h, state) : null;
    },
    async closeAll() {
      for (const h of [...windows.keys()]) await sites.finish(h, { save: false });
    },
  };
  return sites;
};
