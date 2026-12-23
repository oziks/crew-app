// Reminders the user sets on a ticket they do not want to close yet ("run the backfill once it is in prod"). Until it is
// due the ticket waits in Plus tard; when it is, the ticket comes back unread with the reminder's text in its log, and
// a macOS notification says so. Nothing else happens: no status change, no command run.
//   date: due at a time the user picked.
//   wait: the user waits on someone (text names who); due at the date they will follow up.
//   prod: due once the ticket's merged PRs are in production: on working days, from the hour set in the settings,
//         the version the production serves (an URL the user gives) is read every few minutes and compared with the
//         PRs' merge commits in the local repo.
import { execFile } from "node:child_process";
import { repoDir, settingDefaults } from "../config.mjs";
import { ui } from "./texts.mjs";

// Settings, kept in meta as "setting.<key>"; the defaults until the user changes them.
// cleanup.days: a finished ticket's worktree and screenshots go that many days on (cleanup.mjs); 0: never.
// github.rereview: the GitHub login asked to review again after each new commit on a ticket's PR; empty: never.
const BUILTIN = { "github.rereview": "", "prod.url": "", "prod.from": "10:00", "prod.every": "10", "prod.days": "1,2,3,4,5", "cleanup.days": "30" };
// config.json's "settings" give a setup its own starting values (a review bot, the production's version URL).
export const DEFAULTS = { ...BUILTIN, ...Object.fromEntries(Object.entries(settingDefaults()).filter(([k]) => k in BUILTIN).map(([k, v]) => [k, String(v)])) };

export const settings = (db) => {
  const out = { ...DEFAULTS };
  for (const { k, v } of db.prepare("SELECT k, v FROM meta WHERE k LIKE 'setting.%'").all()) out[k.slice(8)] = v;
  return out;
};
export const saveSettings = (db, values) => {
  const put = db.prepare("INSERT INTO meta (k, v) VALUES (?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v");
  const entries = Object.entries(values ?? {}).filter(([k]) => k in DEFAULTS).map(([k, v]) => [k, String(v ?? "").trim()]);
  for (const [k, v] of entries) {
    if (k === "github.rereview" && !/^([A-Za-z0-9](?:[A-Za-z0-9-]{0,38})(\[bot\])?)?$/.test(v)) throw Object.assign(new Error(ui("github.rereview : un login GitHub, vide pour ne rien demander", "github.rereview: a GitHub login, empty to ask no one")), { status: 400 });
    if (k === "cleanup.days" && !/^\d{1,4}$/.test(v)) throw Object.assign(new Error(ui("cleanup.days : un nombre de jours, 0 pour ne jamais nettoyer", "cleanup.days: a number of days, 0 to never clean up")), { status: 400 });
  }
  for (const [k, v] of entries) put.run(`setting.${k}`, v);
  return settings(db);
};

// Is it a time to look at the production? A working day of the settings, from their hour, local time.
export const prodWindow = (s, date) => {
  const days = String(s["prod.days"]).split(",").map(Number);
  const [h, m] = String(s["prod.from"]).split(":").map(Number);
  return days.includes(date.getDay() === 0 ? 7 : date.getDay()) && date.getHours() * 60 + date.getMinutes() >= h * 60 + (m || 0);
};

// The commit the production serves: a version URL that answers its full SHA as plain text (any first commit
// id in a JSON answer would do too).
export const commitIn = (body) => String(body).match(/\b[0-9a-f]{7,40}\b/)?.[0] ?? null;

const run = (cmd, args, opts = {}) => new Promise((resolve, reject) =>
  execFile(cmd, args, { timeout: 60_000, ...opts }, (err, out) => (err ? reject(err) : resolve(String(out).trim()))));

const repo = () => repoDir();

export const createReminders = ({
  db,
  notify = (title, text) => run("osascript", ["-e", "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run", title, text]),
  deployed = async (url) => commitIn(await (await fetch(url, { signal: AbortSignal.timeout(20_000) })).text()),
  mergeCommit = async (prUrl) => run("gh", ["pr", "view", prUrl, "--json", "mergeCommit", "-q", ".mergeCommit.oid"]),
  contains = async (commit, inside) => {
    await run("git", ["-C", repo(), "fetch", "--quiet", "origin"]).catch(() => {});
    return run("git", ["-C", repo(), "merge-base", "--is-ancestor", commit, inside]).then(() => true, () => false);
  },
  clock = () => new Date(),
  onFire = () => {},
}) => {
  const iso = (d) => d.toISOString();
  let lastProd = 0;

  const get = (topicId) => db.prepare("SELECT kind, due_at, text, fired_at, created_at FROM reminders WHERE topic_id = ?").get(topicId) ?? null;

  const set = (topicId, { kind = "date", due_at: dueAt = null, text = "" } = {}) => {
    if (!["date", "prod", "wait"].includes(kind)) throw Object.assign(new Error(`unknown reminder ${kind}`), { status: 400 });
    if (kind !== "prod" && !(dueAt && !Number.isNaN(Date.parse(dueAt)))) throw Object.assign(new Error("a date or wait reminder needs due_at"), { status: 400 });
    if (!db.prepare("SELECT 1 FROM topics WHERE id = ?").get(topicId)) throw Object.assign(new Error(`no topic ${topicId}`), { status: 404 });
    db.prepare(`INSERT INTO reminders (topic_id, kind, due_at, text, created_at) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(topic_id) DO UPDATE SET kind = excluded.kind, due_at = excluded.due_at, text = excluded.text,
        created_at = excluded.created_at, fired_at = NULL`)
      .run(topicId, kind, kind !== "prod" ? iso(new Date(dueAt)) : null, String(text).trim(), iso(clock()));
    return get(topicId);
  };

  const clear = (topicId) => void db.prepare("DELETE FROM reminders WHERE topic_id = ?").run(topicId);

  // Due: the ticket unread again, the reminder in its log; the user is told, unless quiet (a group is told once).
  const fire = async (topicId, text, why, { quiet = false } = {}) => {
    const at = iso(clock());
    const line = `${at} reminder: ${why}${text ? `${ui(" : ", ": ")}${text}` : ""}`;
    db.prepare("UPDATE reminders SET fired_at = ? WHERE topic_id = ?").run(at, topicId);
    db.prepare(`UPDATE topics SET event_at = ?, last_kind = 'reminder',
      log = CASE WHEN log = '' THEN ? ELSE log || char(10) || ? END WHERE id = ?`).run(at, line, line, topicId);
    onFire({ topic_id: topicId, text, why });
    if (!quiet) await notify(`#${topicId} · ${why}`, text || ui("Rappel", "Reminder"), [topicId]).catch(() => {});
  };

  const tick = async () => {
    const now = clock();
    const pending = db.prepare(`SELECT r.topic_id, r.kind, r.due_at, r.text FROM reminders r JOIN topics t ON t.id = r.topic_id
      WHERE r.fired_at IS NULL AND t.state NOT IN ('done', 'ignored')`).all();
    for (const r of pending.filter((r) => r.kind !== "prod" && Date.parse(r.due_at) <= now.getTime())) {
      await fire(r.topic_id, r.text, r.kind === "wait" ? ui("À relancer", "Follow up") : ui("Rappel", "Reminder"));
    }

    const prod = pending.filter((r) => r.kind === "prod");
    const s = settings(db);
    if (!prod.length || !s["prod.url"] || !prodWindow(s, now) || now.getTime() - lastProd < Number(s["prod.every"]) * 60_000) return;
    lastProd = now.getTime();
    let live;
    try { live = await deployed(s["prod.url"]); } catch { return; } // offline: next time
    if (!live) return;
    // Those in prod with this deploy are told in one notification, not one each.
    const shipped = [];
    for (const r of prod) {
      const prs = db.prepare("SELECT url FROM prs WHERE topic_id = ? AND state = 'merged'").all(r.topic_id);
      if (!prs.length) continue; // nothing merged yet: nothing to wait for in prod
      let all = true;
      for (const { url } of prs) {
        const commit = await mergeCommit(url).catch(() => null);
        if (!commit || !(await contains(commit, live))) { all = false; break; }
      }
      if (all) { await fire(r.topic_id, r.text, ui("En prod", "In production"), { quiet: true }); shipped.push(r); }
    }
    if (shipped.length === 1) await notify(`#${shipped[0].topic_id} · ${ui("En prod", "In production")}`, shipped[0].text || ui("Rappel", "Reminder"), [shipped[0].topic_id]).catch(() => {});
    if (shipped.length > 1) {
      await notify(ui(`${shipped.length} tickets en prod`, `${shipped.length} tickets in production`), shipped.map((r) => `#${r.topic_id}${r.text ? ` ${r.text}` : ""}`).join("\n").slice(0, 240),
        shipped.map((r) => r.topic_id)).catch(() => {});
    }
  };

  return { get, set, clear, tick };
};
