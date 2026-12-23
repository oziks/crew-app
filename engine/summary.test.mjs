import assert from "node:assert/strict";
import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { Summaries, entries, pageText, parseAnswer } from "./summary.mjs";

const setup = (answer = '{"summary": "Il faut corriger add().", "since": null}') => {
  const db = new DatabaseSync(":memory:");
  db.exec(`CREATE TABLE topics (id INTEGER PRIMARY KEY, page_id TEXT, title TEXT, log TEXT, notion_status TEXT, notion_closed INTEGER DEFAULT 0,
      state TEXT, event_at TEXT, seen_at TEXT);
    CREATE TABLE agents (id INTEGER PRIMARY KEY, topic_id INTEGER, kind TEXT, status TEXT);
    CREATE TABLE prs (url TEXT, topic_id INTEGER);
    CREATE TABLE summaries (topic_id INTEGER PRIMARY KEY, text TEXT NOT NULL, since TEXT, upto TEXT, at TEXT NOT NULL);`);
  db.prepare("INSERT INTO topics VALUES (1, 'p1', 'add() soustrait', ?, 'In progress', 0, 'doing', '2026-12-14T10:00:00.000Z', '2026-12-14T09:30:00.000Z')")
    .run("2026-12-14T09:00:00.000Z assigned: Assigné à toi\n2026-12-14T10:00:00.000Z comment: Léa : toujours cassé\nsur la prod");
  const prompts = [];
  const s = new Summaries({ db, ask: async (p) => { prompts.push(p); return answer; }, page: async () => "add(a, b) renvoie a - b" });
  return { db, s, prompts };
};

test("the log reads as entries, continuation lines included", () => {
  assert.deepEqual(entries("2026-12-14T09:00:00.000Z assigned: A\n2026-12-14T10:00:00.000Z comment: B\nC"), [
    { at: "2026-12-14T09:00:00.000Z", kind: "assigned", text: "A" },
    { at: "2026-12-14T10:00:00.000Z", kind: "comment", text: "B\nC" },
  ]);
});

test("a page reads as its blocks' text, capped", () => {
  const blocks = [{ type: "paragraph", paragraph: { rich_text: [{ plain_text: "ab" }, { plain_text: "cd" }] } }, { type: "divider", divider: {} }];
  assert.equal(pageText(blocks), "abcd");
  assert.equal(pageText(blocks, 2), "ab…");
});

test("the answer is the JSON in the model's text", () => {
  assert.deepEqual(parseAnswer('Voici :\n{"summary": " S ", "since": ""}'), { summary: "S", since: null });
  assert.throws(() => parseAnswer('{"summary": ""}'));
});

test("a missing summary is written once, then served from the cache", async () => {
  const { s, prompts } = setup();
  assert.deepEqual(s.get(1), { topic_id: 1, summary: null, since: null, at: null, pending: true });
  s.get(1); // a second ask while it runs starts nothing more
  await s.running.get(1);
  const got = s.get(1);
  assert.equal(got.summary, "Il faut corriger add().");
  assert.equal(got.pending, false);
  assert.equal(prompts.length, 1);
  assert.match(prompts[0], /NEW 2026-12-14T10:00:00.000Z comment: Léa : toujours cassé\nsur la prod/);
  assert.doesNotMatch(prompts[0], /NEW 2026-12-14T09:00/);
  assert.match(prompts[0], /add\(a, b\) renvoie a - b/);
});

test("a new Notion event makes it stale; reading it does not", async () => {
  const { db, s, prompts } = setup();
  s.get(1); await s.running.get(1);
  db.prepare("UPDATE topics SET seen_at = '2026-12-14T11:00:00.000Z' WHERE id = 1").run();
  assert.equal(s.get(1).pending, false);
  db.prepare("UPDATE topics SET event_at = '2026-12-14T12:00:00.000Z' WHERE id = 1").run();
  assert.equal(s.get(1).pending, true);
  await s.running.get(1);
  assert.equal(prompts.length, 2);
});

test("an unreadable page still makes a summary; a bad answer keeps the old one", async () => {
  const { db, s } = setup("pas du json");
  s.page = async () => { throw new Error("403"); };
  s.get(1); await s.running.get(1);
  assert.equal(s.get(1).summary, null);
  assert.equal(s.running.size, 1); // still stale, so it tries again on the next read
  await s.running.get(1);
  assert.equal(db.prepare("SELECT count(*) n FROM summaries").get().n, 0);
});

test("an unknown ticket is a 404", () => {
  const { s } = setup();
  assert.throws(() => s.get(9), (e) => e.status === 404);
});

test("a log line may say who: kind@who, read back with its name before the text", () => {
  const e = entries("2026-12-23T10:00:00.000Z status@Vincent Mazza: Statut de ton ticket, Status : A → B\n2026-12-23T11:00:00.000Z manual: Ajouté");
  assert.deepEqual(e.map((x) => [x.kind, x.who ?? null]), [["status", "Vincent Mazza"], ["manual", null]]);
  assert.match(e[0].text, /^Vincent Mazza · Statut/);
});
