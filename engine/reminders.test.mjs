import test from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDb } from "../notion.mjs";
import { createReminders, prodWindow, commitIn, settings, saveSettings, DEFAULTS } from "./reminders.mjs";

const setup = (over = {}) => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "rem-")), "inbox.db"));
  const topic = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at, seen_at)
    VALUES ('p', 'Drift', 'u', 'assigned', '', 'triaged', 'x', 'x', '2026-12-17T09:00:00.000Z') RETURNING id`).get().id;
  let now = new Date("2026-12-17T14:00:00.000Z"); // a Thursday
  const told = [];
  const r = createReminders({ db, clock: () => now, notify: async (title, text) => told.push(`${title} | ${text}`), ...over });
  return { db, topic, r, told, at: (iso) => { now = new Date(iso); } };
};
const row = (db, id) => db.prepare(`SELECT event_at, log, last_kind FROM topics WHERE id = ?`).get(id);

test("a date reminder waits, then brings the ticket back unread with its text, and tells Alex", async () => {
  const { db, topic, r, told, at } = setup();
  r.set(topic, { kind: "date", due_at: "2026-12-18T09:30:00.000Z", text: "Lancer le backfill" });
  await r.tick();
  assert.equal(row(db, topic).event_at, null, "not due: nothing moves");
  at("2026-12-18T09:31:00.000Z");
  await r.tick();
  const t = row(db, topic);
  assert.equal(t.event_at, "2026-12-18T09:31:00.000Z");
  assert.equal(t.last_kind, "reminder");
  assert.match(t.log, /reminder: Rappel : Lancer le backfill$/);
  assert.deepEqual(told, [`#${topic} · Rappel | Lancer le backfill`]);
  assert.ok(r.get(topic).fired_at);
  await r.tick();
  assert.equal(told.length, 1, "once");
});

test("waiting on someone: a wait reminder needs its follow-up date, then brings the ticket back to follow up", async () => {
  const { db, topic, r, told, at } = setup();
  assert.throws(() => r.set(topic, { kind: "wait", text: "Robin" }), { status: 400 });
  r.set(topic, { kind: "wait", due_at: "2026-12-18T09:00:00.000Z", text: "Robin" });
  assert.equal(r.get(topic).kind, "wait");
  await r.tick();
  assert.equal(told.length, 0, "before the follow-up date, nothing");
  at("2026-12-18T09:01:00.000Z");
  await r.tick();
  assert.match(row(db, topic).log, /reminder: À relancer : Robin$/);
  assert.deepEqual(told, [`#${topic} · À relancer | Robin`]);
});

test("a reminder is checked: a date one needs a date, and a closed ticket's never fires", async () => {
  const { db, topic, r, told, at } = setup();
  assert.throws(() => r.set(topic, { kind: "date" }), { status: 400 });
  assert.throws(() => r.set(topic, { kind: "soon", due_at: "2026-12-18T09:30:00.000Z" }), { status: 400 });
  r.set(topic, { kind: "date", due_at: "2026-12-18T09:30:00.000Z" });
  db.prepare("UPDATE topics SET state = 'done' WHERE id = ?").run(topic);
  at("2026-12-19T00:00:00.000Z");
  await r.tick();
  assert.equal(told.length, 0);
  r.clear(topic);
  assert.equal(r.get(topic), null);
});

test("a prod reminder fires once every merged PR of the ticket is in the commit production serves", async () => {
  const live = { sha: "aaaaaaa" };
  const reads = [];
  const { db, topic, r, told, at } = setup({
    deployed: async (url) => { reads.push(url); return live.sha; },
    mergeCommit: async () => "m1",
    contains: async (commit, inside) => commit === "m1" && inside === "bbbbbbb",
  });
  db.prepare("INSERT INTO prs (url, number, topic_id, state, created_at) VALUES ('pr1', 1, ?, 'merged', 'x')").run(topic);
  r.set(topic, { kind: "prod", text: "Lancer le backfill" });
  saveSettings(db, { "prod.url": "", "prod.every": "10" });
  await r.tick();
  assert.equal(reads.length, 0, "no version URL set: never looked at");
  saveSettings(db, { "prod.url": "https://example.test/version" });
  at("2026-12-18T08:00:00"); // Friday 8:00 local: before the window
  await r.tick();
  assert.equal(reads.length, 0);
  at("2026-12-18T10:05:00");
  await r.tick();
  assert.equal(reads.length, 1);
  assert.equal(told.length, 0, "production does not have it yet");
  at("2026-12-18T10:09:00");
  await r.tick();
  assert.equal(reads.length, 1, "every 10 minutes, not every tick");
  live.sha = "bbbbbbb";
  at("2026-12-18T10:16:00");
  await r.tick();
  assert.deepEqual(told, [`#${topic} · En prod | Lancer le backfill`]);
  assert.match(row(db, topic).log, /reminder: En prod : Lancer le backfill$/);
});

test("tickets reaching prod with the same deploy are told in one notification", async () => {
  const { db, topic, r, told, at } = setup({ deployed: async () => "bbbbbbb", mergeCommit: async () => "m1", contains: async () => true });
  const t2 = db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at)
    VALUES ('p2', 'Autre', 'u', 'assigned', '', 'doing', 'x', 'x') RETURNING id`).get().id;
  for (const [t, n] of [[topic, 1], [t2, 2]]) {
    db.prepare("INSERT INTO prs (url, number, topic_id, state, created_at) VALUES (?, ?, ?, 'merged', 'x')").run(`pr${n}`, n, t);
    r.set(t, { kind: "prod", text: n === 1 ? "Clore" : "" });
  }
  saveSettings(db, { "prod.url": "https://example.test/version" });
  at("2026-12-18T10:05:00");
  await r.tick();
  assert.deepEqual(told, [`2 tickets en prod | #${topic} Clore\n#${t2}`]);
  assert.ok(r.get(topic).fired_at && r.get(t2).fired_at, "both fired, both back unread");
});

test("the production window: working days of the settings, from their hour; the commit read from any answer", () => {
  const s = { ...DEFAULTS };
  assert.equal(prodWindow(s, new Date("2026-12-18T10:00:00")), true); // Friday 10:00
  assert.equal(prodWindow(s, new Date("2026-12-18T09:59:00")), false);
  assert.equal(prodWindow(s, new Date("2026-12-19T11:00:00")), false); // Saturday
  assert.equal(commitIn('{"version":"1.2.3","commit":"4f2a9c1e"}'), "4f2a9c1e");
  assert.equal(commitIn("936948adea0beea00d43392f2916aca923c750d4\n"), "936948adea0beea00d43392f2916aca923c750d4"); // a production's answer
  assert.equal(commitIn("no commit here"), null);
});

test("settings: defaults, saved values, unknown keys ignored", () => {
  const { db } = setup();
  assert.equal(settings(db)["prod.from"], "10:00");
  const s = saveSettings(db, { "prod.from": " 10:30 ", nope: "x" });
  assert.equal(s["prod.from"], "10:30");
  assert.equal(s.nope, undefined);
});
