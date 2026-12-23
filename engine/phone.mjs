// Crew on the user's phone, at home: a small PWA the engine serves on the Wi-Fi, to see the fleet and answer what waits
// on them (a tool's permission, a question, a plan), each with its context. Nothing else goes through it: no agent
// started, no setting, no card applied (those stay in Crew).
//
// Two servers, both on the LAN:
// - setup (http, SETUP_PORT): the first page the QR opens in Safari, to install Crew's local certificate authority
//   (mkcert's, its public certificate only), then go to the app. Nothing private on it.
// - app (https, PORT): the PWA and its API, with a certificate mkcert signs for the Mac's .local name and LAN address.
//   Every API call but pairing carries the phone's own token.
//
// Pairing: Crew asks the engine for a code (6 characters, 5 minutes, used once) and shows it with the QR; the app,
// once installed (iOS keeps an installed app's storage apart from Safari's), asks for it and trades it for its token.
// Only a hash of the token is kept, and Crew lists the phones and removes one.
import { createServer as createHttp } from "node:http";
import { createServer as createHttps } from "node:https";
import { ui } from "./texts.mjs";
import { uiLanguage } from "../config.mjs";
import { createHash, randomBytes, randomInt, timingSafeEqual } from "node:crypto";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { networkInterfaces, homedir, hostname } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { sendPush, vapidKeys } from "./push.mjs";

export const PORT = 47822;
export const SETUP_PORT = 47823;
const CODE_TTL = 5 * 60_000;
const ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"; // no 0/O, 1/I/L: read on a screen, typed on a phone
const STATIC = join(dirname(fileURLToPath(import.meta.url)), "phone");

const hash = (token) => createHash("sha256").update(token).digest("hex");

// The Mac as the phone reaches it: its Bonjour name, and its LAN address as a fallback.
export const lanHost = () => {
  let name = null;
  try { name = execFileSync("scutil", ["--get", "LocalHostName"], { encoding: "utf8" }).trim(); } catch { /* not a Mac */ }
  return `${name || hostname().replace(/\.local$/, "")}.local`;
};
export const lanAddress = () => Object.values(networkInterfaces()).flat()
  .find((i) => i && i.family === "IPv4" && !i.internal && /^(192\.168|10\.|172\.(1[6-9]|2\d|3[01]))/.test(i.address))?.address ?? null;

// Who may reach the phone's servers: this network only. IPv4: private and link-local ranges. IPv6: link-local, unique
// local, and the Mac's own /64 prefixes (a phone on the same Wi-Fi takes an address there). A global IPv6 address from
// elsewhere is refused, in case the router lets IPv6 in.
export const localPeer = (address, ownPrefixes = ownV6Prefixes()) => {
  const a = String(address ?? "").replace(/^::ffff:/i, "").toLowerCase();
  if (/^(127\.|10\.|192\.168\.|169\.254\.|172\.(1[6-9]|2\d|3[01])\.)/.test(a)) return true;
  if (a === "::1" || /^fe[89ab][0-9a-f]:/.test(a) || /^f[cd][0-9a-f]{2}:/.test(a)) return true;
  return a.includes(":") && ownPrefixes.some((p) => prefix64(a) === p);
};
const expand = (a) => {
  const [head, tail = ""] = a.split("::");
  const h = head ? head.split(":") : [];
  const t = tail ? tail.split(":") : [];
  return [...h, ...Array(Math.max(0, 8 - h.length - t.length)).fill("0"), ...t].map((x) => x.padStart(4, "0"));
};
const prefix64 = (a) => expand(a.split("%")[0]).slice(0, 4).join(":");
export const ownV6Prefixes = () => Object.values(networkInterfaces()).flat()
  .filter((i) => i && i.family === "IPv6" && !i.internal && !/^fe[89ab]/i.test(i.address)).map((i) => prefix64(i.address));

export const createPhones = (db, { now = () => Date.now() } = {}) => {
  db.exec(`CREATE TABLE IF NOT EXISTS phones (id INTEGER PRIMARY KEY, name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE,
    paired_at TEXT NOT NULL, seen_at TEXT)`);
  if (!db.prepare("SELECT 1 FROM pragma_table_info('phones') WHERE name = 'push'").get()) db.exec("ALTER TABLE phones ADD COLUMN push TEXT");
  let code = null; // { value, until }
  let tries = []; // failed pairings' times: five a minute at most

  return {
    // A fresh code, the last one dropped.
    code() {
      const value = Array.from({ length: 6 }, () => ALPHABET[randomInt(ALPHABET.length)]).join("");
      code = { value, until: now() + CODE_TTL };
      return { code: value, expires_at: new Date(code.until).toISOString() };
    },
    // The code traded for a token, once. A wrong code counts against the minute's five tries.
    pair(given, name = ui("Téléphone", "Phone")) {
      tries = tries.filter((t) => now() - t < 60_000);
      if (tries.length >= 5) throw Object.assign(new Error(ui("Trop d'essais : attends une minute.", "Too many tries: wait a minute.")), { status: 429 });
      const ok = code && now() < code.until && typeof given === "string"
        && given.trim().toUpperCase().length === code.value.length
        && timingSafeEqual(Buffer.from(given.trim().toUpperCase()), Buffer.from(code.value));
      if (!ok) {
        tries.push(now());
        throw Object.assign(new Error(ui("Code invalide ou expiré : demande-en un nouveau dans Crew.", "Invalid or expired code: ask Crew for a new one.")), { status: 403 });
      }
      code = null;
      const token = randomBytes(32).toString("base64url");
      const at = new Date(now()).toISOString();
      const { lastInsertRowid } = db.prepare("INSERT INTO phones (name, token_hash, paired_at, seen_at) VALUES (?, ?, ?, ?)")
        .run(String(name).slice(0, 60) || ui("Téléphone", "Phone"), hash(token), at, at);
      return { token, id: Number(lastInsertRowid) };
    },
    // The phone a token belongs to, its last visit noted; null: none (removed, or never paired).
    check(token) {
      if (!token) return null;
      const p = db.prepare("SELECT id, name FROM phones WHERE token_hash = ?").get(hash(token));
      if (p) db.prepare("UPDATE phones SET seen_at = ? WHERE id = ?").run(new Date(now()).toISOString(), p.id);
      return p ?? null;
    },
    list: () => db.prepare("SELECT id, name, paired_at, seen_at, push IS NOT NULL AS notifies FROM phones ORDER BY id").all()
      .map((p) => ({ ...p, notifies: Boolean(p.notifies) })),
    // Its push subscription (null: notifications off), and every phone's that has one.
    subscribe: (id, sub) => db.prepare("UPDATE phones SET push = ? WHERE id = ?").run(sub ? JSON.stringify(sub) : null, id),
    subscriptions: () => db.prepare("SELECT id, push FROM phones WHERE push IS NOT NULL").all().map((p) => ({ id: p.id, sub: JSON.parse(p.push) })),
    remove: (id) => db.prepare("DELETE FROM phones WHERE id = ?").run(id),
  };
};

// What waits on the user, as the phone shows it: each open request with what it is about and the agent's last words,
// the cards (to apply in Crew), and the fleet at work.
export const feed = (engine) => {
  const agents = engine.list().filter((a) => a.status !== "ended");
  const lastTexts = (id) => engine.db.prepare(`SELECT json_extract(data, '$.text') AS text FROM agent_events
    WHERE agent_id = ? AND type = 'text' ORDER BY seq DESC LIMIT 2`).all(id).map((r) => r.text).filter(Boolean).reverse();
  const asked = (id, request) => {
    const row = engine.db.prepare(`SELECT data, at FROM agent_events WHERE agent_id = ? AND type = 'permission'
      AND json_extract(data, '$.request_id') = ? ORDER BY seq DESC LIMIT 1`).get(id, request);
    return row ? { ...JSON.parse(row.data), at: row.at } : null;
  };
  const who = (a) => ({ agent_id: a.id, label: a.label ?? null, kind: a.kind, topic_id: a.topic_id, title: a.title ?? null });
  const requests = agents.flatMap((a) => a.pending.map((r) => {
    const p = asked(a.id, r);
    return p && { ...who(a), request_id: r, tool: p.tool, input: p.input ?? {}, reason: p.reason ?? null, at: p.at, context: lastTexts(a.id) };
  }).filter(Boolean)).sort((x, y) => x.at.localeCompare(y.at));
  const cards = agents.flatMap((a) => a.proposals.map((p) => ({ ...who(a), id: p.id, reason: p.reason, actions: p.actions, at: p.at })));
  const fleet = agents.filter((a) => ["working", "preparing"].includes(a.status) || a.pending.length)
    .map((a) => ({ ...who(a), status: a.status, activity: a.activity, suite: a.suite }));
  return { requests, cards, fleet };
};

// A request as a notification: who asks, and what in one line. Tapping it opens the app on it: no action button, the
// answer is given with its context in front.
export const notice = (engine, e) => {
  const a = engine.db.prepare("SELECT a.kind, a.topic_id, t.title FROM agents a LEFT JOIN topics t ON t.id = a.topic_id WHERE a.id = ?").get(e.agent_id) ?? {};
  const d = e.data ?? {};
  const line = (x, n = 110) => { const t = String(x ?? "").replace(/\s+/g, " ").trim(); return t.length > n ? `${t.slice(0, n - 1)}…` : t; };
  const body = d.tool === "AskUserQuestion" ? ui(`Question : ${line(d.input?.questions?.[0]?.question)}`, `Question: ${line(d.input?.questions?.[0]?.question)}`)
    : d.tool === "ExitPlanMode" ? ui("Un plan attend ton accord", "A plan waits for your approval")
    : d.tool === "Bash" ? ui(`Autorisation : ${line(d.input?.command)}`, `Permission: ${line(d.input?.command)}`)
    : ui(`Autorisation : ${d.tool}${d.reason ? ` (${d.reason})` : ""}`, `Permission: ${d.tool}${d.reason ? ` (${d.reason})` : ""}`);
  const who = a.topic_id ? `#${a.topic_id} ${line(a.title, 60)}` : a.kind === "assistant" ? "Assistant" : `Agent ${e.agent_id}`;
  const waiting = engine.list().reduce((n, x) => n + (x.status === "ended" ? 0 : x.pending.length), 0);
  return { title: who, body, tag: `${e.agent_id}:${d.request_id}`, badge: waiting, url: `/#${e.agent_id}:${d.request_id}` };
};

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
  ".webmanifest": "application/manifest+json", ".png": "image/png", ".svg": "image/svg+xml" };
const send = (res, status, body, type = "application/json") => {
  res.writeHead(status, { "content-type": type, "cache-control": "no-store", "x-content-type-options": "nosniff" });
  res.end(typeof body === "string" || Buffer.isBuffer(body) ? body : JSON.stringify(body));
};
const body = async (req) => {
  let raw = "";
  for await (const c of req) { raw += c; if (raw.length > 200_000) throw Object.assign(new Error("too large"), { status: 413 }); }
  try { return raw ? JSON.parse(raw) : {}; } catch { throw Object.assign(new Error("invalid JSON"), { status: 400 }); }
};
// A page gets Crew's app language written in ({{LANGUAGE}}): the phone's own wins when it is French or English.
const file = (res, name, language) => {
  const path = join(STATIC, name);
  if (!name || name.includes("..") || !existsSync(path)) return send(res, 404, { error: "not found" });
  const ext = name.slice(name.lastIndexOf("."));
  const content = ext === ".html" ? readFileSync(path, "utf8").replaceAll("{{LANGUAGE}}", language()) : readFileSync(path);
  send(res, 200, content, TYPES[ext] ?? "application/octet-stream");
};

// The app's requests: its files, pairing, then only with a phone's token: the feed and an answer.
// publicKey: the engine's VAPID key, for the app to subscribe to its pushes (null: no notifications here).
export const phoneHandler = (engine, phones, { publicKey = null, peer = localPeer, language = uiLanguage } = {}) => async (req, res) => {
  try {
    if (!peer(req.socket.remoteAddress)) { req.socket.destroy(); return; }
    const url = new URL(req.url, "https://phone");
    const p = url.pathname;
    if (req.method === "GET" && !p.startsWith("/api/")) return file(res, p === "/" ? "index.html" : p.slice(1), language);
    if (req.method === "POST" && p === "/api/pair") {
      const { code, name } = await body(req);
      return send(res, 201, phones.pair(code, name));
    }
    const phone = phones.check((req.headers.authorization ?? "").replace(/^Bearer /, ""));
    if (!phone) return send(res, 401, { error: ui("Ce téléphone n'est plus appairé : refais l'appairage depuis Crew.", "This phone is no longer paired: pair it again from Crew.") });
    if (req.method === "GET" && p === "/api/feed") return send(res, 200, feed(engine));
    if (req.method === "GET" && p === "/api/push") return send(res, 200, { key: publicKey, on: Boolean(phones.list().find((x) => x.id === phone.id)?.notifies) });
    if (req.method === "PUT" && p === "/api/push") {
      const { subscription } = await body(req);
      const ok = subscription == null || (typeof subscription.endpoint === "string" && /^https:\/\//.test(subscription.endpoint)
        && typeof subscription.keys?.p256dh === "string" && typeof subscription.keys?.auth === "string");
      if (!ok) return send(res, 400, { error: "invalid subscription" });
      phones.subscribe(phone.id, subscription && { endpoint: subscription.endpoint, keys: { p256dh: subscription.keys.p256dh, auth: subscription.keys.auth } });
      return send(res, 200, { ok: true });
    }
    const m = p.match(/^\/api\/agents\/(\d+)\/answers\/([\w-]+)$/);
    if (req.method === "POST" && m) {
      const { allow, message, input } = await body(req);
      // Never "toujours autoriser" from the phone: a standing rule is set in Crew, where its scope shows.
      engine.answer(Number(m[1]), m[2], { allow: Boolean(allow), message: message ? `${message} (from the phone)` : null, input: input ?? undefined });
      return send(res, 202, { ok: true });
    }
    return send(res, 404, { error: "not found" });
  } catch (e) {
    send(res, e.status ?? 500, { error: e.message });
  }
};

// The setup page and the certificate authority's public certificate, over plain http: what a phone needs before it
// can trust the app's https.
export const setupHandler = ({ caFile, appUrl, peer = localPeer, language = uiLanguage }) => (req, res) => {
  if (!peer(req.socket.remoteAddress)) { req.socket.destroy(); return; }
  const p = new URL(req.url, "http://setup").pathname;
  if (p === "/crew-ca.crt") {
    res.writeHead(200, { "content-type": "application/x-x509-ca-cert", "content-disposition": 'attachment; filename="Crew.crt"' });
    return res.end(readFileSync(caFile));
  }
  if (p === "/") {
    const html = readFileSync(join(STATIC, "setup.html"), "utf8").replaceAll("{{APP_URL}}", appUrl).replaceAll("{{LANGUAGE}}", language());
    return send(res, 200, html, "text/html; charset=utf-8");
  }
  if (p === "/lang.js") return file(res, "lang.js", language);
  send(res, 404, { error: "not found" });
};

// mkcert's certificate for the Mac's names, made once (again when the LAN address changed), next to the inbox.
export const ensureCert = (dir = join(homedir(), ".notion-inbox", "phone"), { host = lanHost(), address = lanAddress() } = {}) => {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const cert = join(dir, "cert.pem");
  const key = join(dir, "key.pem");
  const names = [host, address, "localhost"].filter(Boolean);
  const stamp = join(dir, "names");
  const same = existsSync(stamp) && readFileSync(stamp, "utf8") === names.join(",");
  if (!existsSync(cert) || !same) {
    execFileSync("mkcert", ["-cert-file", cert, "-key-file", key, ...names], { stdio: "ignore" });
    writeFileSync(stamp, names.join(","));
  }
  const caroot = execFileSync("mkcert", ["-CAROOT"], { encoding: "utf8" }).trim();
  return { cert, key, ca: join(caroot, "rootCA.pem"), host, address };
};

// Both servers on the LAN, only while the user has the phone on (Réglages › Téléphone): off, nothing listens beyond the
// Mac. Returns what Crew shows (the setup URL is the QR's) and close().
export const startPhone = (engine, phones, { port = PORT, setupPort = SETUP_PORT } = {}) => {
  const c = ensureCert();
  const keys = vapidKeys(join(dirname(c.cert), "vapid.json"));
  const appUrl = `https://${c.host}:${port}/`;
  const app = createHttps({ cert: readFileSync(c.cert), key: readFileSync(c.key) }, phoneHandler(engine, phones, { publicKey: keys.publicKey })).listen({ port, host: "::", ipv6Only: false });
  const setup = createHttp(setupHandler({ caFile: c.ca, appUrl })).listen({ port: setupPort, host: "::", ipv6Only: false });
  // Each new request, pushed to every phone with notifications on; one whose subscription is gone stops being sent to.
  const notify = (e) => {
    if (e.type !== "permission") return;
    let message;
    try { message = notice(engine, e); } catch { return; }
    for (const { id, sub } of phones.subscriptions()) {
      sendPush(sub, message, keys).then((status) => { if (status === 404 || status === 410) phones.subscribe(id, null); })
        .catch((err) => console.error(`push: ${err.message}`));
    }
  };
  const before = engine.onEvent;
  engine.onEvent = (e) => { before(e); notify(e); };
  // Any message to every phone with notifications on (Crew's À moi): how many it went to.
  const push = (message) => {
    const subs = phones.subscriptions();
    for (const { id, sub } of subs) {
      sendPush(sub, message, keys).then((status) => { if (status === 404 || status === 410) phones.subscribe(id, null); })
        .catch((err) => console.error(`push: ${err.message}`));
    }
    return subs.length;
  };
  return { appUrl, setupUrl: `http://${c.host}:${setupPort}/`, host: c.host, address: c.address, push,
    close: () => { app.close(); setup.close(); engine.onEvent = before; } };
};
