import assert from "node:assert/strict";
import { DatabaseSync } from "node:sqlite";
import { test } from "node:test";
import { mergeDuplicateTopics, openDb, recordTopic, UNREAD } from "./notion.mjs";

const page = { id: "p1" };
const ev = (kind) => ({ kind, detail: kind });
const unread = (db, id) => Boolean(db.prepare(`SELECT ${UNREAD} AS u FROM topics t WHERE id = ?`).get(id).u);
const row = (db, id) => db.prepare("SELECT state, last_kind FROM topics WHERE id = ?").get(id);

test("a new Notion event on a ticket in progress keeps it in progress and makes it unread", () => {
  const db = openDb(":memory:");
  const id = recordTopic(db, { page, title: "T", url: "u", events: [ev("assigned")], now: "2026-12-12T10:00:00Z" });
  assert.deepEqual({ ...row(db, id) }, { state: "triaged", last_kind: "assigned" });
  assert.equal(unread(db, id), true);

  db.prepare("UPDATE topics SET state = 'doing', seen_at = '2026-12-12T11:00:00Z' WHERE id = ?").run(id);
  assert.equal(unread(db, id), false);

  assert.equal(recordTopic(db, { page, title: "T", url: "u", events: [ev("comment")], now: "2026-12-12T12:00:00Z" }), id);
  assert.deepEqual({ ...row(db, id) }, { state: "doing", last_kind: "comment" });
  assert.equal(unread(db, id), true);
});

test("migration: old 'new' topics become to do + unread, the others to do as they were and read", () => {
  const path = `${process.env.TMPDIR ?? "/tmp"}/inbox-migrate-${process.pid}.db`;
  const old = new DatabaseSync(path);
  old.exec(`CREATE TABLE topics (id INTEGER PRIMARY KEY AUTOINCREMENT, page_id TEXT NOT NULL, title TEXT, url TEXT,
    kinds TEXT NOT NULL, log TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'new', created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
    INSERT INTO topics (page_id, kinds, log, state, created_at, updated_at) VALUES
      ('a', 'assigned,comment', '', 'new', 'x', '2026-12-12T10:00:00Z'),
      ('b', 'status', '', 'doing', 'x', '2026-12-12T10:00:00Z');`);
  old.close();
  const db = openDb(path);
  assert.deepEqual({ ...row(db, 1) }, { state: "triaged", last_kind: "comment" });
  assert.equal(unread(db, 1), true);
  assert.deepEqual({ ...row(db, 2) }, { state: "doing", last_kind: "status" });
  assert.equal(unread(db, 2), false);
});

test("silent events open a topic to do and already read; a later event makes it unread", () => {
  const db = openDb(":memory:");
  const id = recordTopic(db, { page, title: "T", url: "u", events: [{ ...ev("assigned"), silent: true }], now: "2026-12-12T10:00:00Z" });
  assert.deepEqual({ ...row(db, id) }, { state: "triaged", last_kind: "assigned" });
  assert.equal(unread(db, id), false);
  recordTopic(db, { page, title: "T", url: "u", events: [ev("status")], now: "2026-12-12T12:00:00Z" });
  assert.equal(unread(db, id), true);
});

test("a silent event on an open topic is logged without making it unread", () => {
  const db = openDb(":memory:");
  const id = recordTopic(db, { page, title: "T", url: "u", events: [ev("comment")], now: "2026-12-12T10:00:00Z" });
  db.prepare("UPDATE topics SET seen_at = '2026-12-12T11:00:00Z' WHERE id = ?").run(id);
  recordTopic(db, { page, title: "T", url: "u", events: [{ kind: "assigned", detail: "self", silent: true }], now: "2026-12-12T12:00:00Z" });
  assert.equal(unread(db, id), false);
  assert.match(db.prepare("SELECT log FROM topics WHERE id = ?").get(id).log, /self/);
});

// DS-194 and 20 others: an event on a ticket the user had closed opened a second topic for the same Notion page.
test("a closed ticket keeps its one topic: moved on is logged, anything new brings it back to do", () => {
  const db = openDb(":memory:");
  const id = recordTopic(db, { page, title: "T", url: "u", events: [ev("assigned")], now: "2026-12-12T10:00:00Z" });
  db.prepare("UPDATE topics SET state = 'done', seen_at = '2026-12-12T11:00:00Z' WHERE id = ?").run(id);
  const done = { kind: "status", detail: "Lifecycle : Fixed next deploy → Success", to: "✅ Success" };
  assert.equal(recordTopic(db, { page, title: "T", url: "u", events: [done], now: "2026-12-12T12:00:00Z" }), id);
  assert.equal(row(db, id).state, "done");
  assert.equal(unread(db, id), false);
  assert.match(db.prepare("SELECT log FROM topics WHERE id = ?").get(id).log, /Fixed next deploy → Success/);
  // A muted author's batch never reopens it.
  assert.equal(recordTopic(db, { page, title: "T", url: "u", events: [ev("comment")], now: "2026-12-12T12:30:00Z", state: "ignored" }), id);
  assert.equal(row(db, id).state, "done");
  // Reopened in Notion, or a comment: the same topic, to do and unread.
  const reopened = { kind: "status", detail: "Lifecycle : Success → Ongoing", to: "🔨 Ongoing" };
  assert.equal(recordTopic(db, { page, title: "T", url: "u", events: [reopened], now: "2026-12-12T13:00:00Z" }), id);
  assert.deepEqual([row(db, id).state, unread(db, id)], ["triaged", true]);
  assert.equal(db.prepare("SELECT count(*) n FROM topics").get().n, 1);
});

test("the topics a page already has fold into its first, PRs, agents and notes moved over; then page_id is unique", () => {
  const db = openDb(":memory:");
  db.exec("DROP INDEX topics_page");
  const add = (pageId, state, at) => db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, event_at, seen_at, notion_status, created_at, updated_at)
    VALUES (?, 'T', 'u', ?, ?, ?, ?, NULL, ?, ?, ?) RETURNING id`).get(pageId, state === "done" ? "assigned" : "status", `${at} log`, state, at, state, at, at).id;
  const first = add("pg", "done", "2026-12-21T10:00:00Z");
  const second = add("pg", "done", "2026-12-21T12:00:00Z");
  const third = add("pg", "triaged", "2026-12-22T13:00:00Z");
  const other = add("other", "done", "2026-12-20T10:00:00Z");
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at) VALUES ('a', 1, ?, 'x'), ('b', 2, ?, 'x')").run(first, second);
  db.prepare("INSERT INTO agents (topic_id, kind, session_id, started_at) VALUES (?, 'fix', 's', 'x')").run(second);
  db.prepare("INSERT INTO topic_notes (topic_id, text, at) VALUES (?, 'mine', 'x'), (?, 'lost', 'x')").run(first, second);
  db.prepare("INSERT INTO reminders (topic_id, kind, text, created_at) VALUES (?, 'prod', 'check', 'x')").run(third);
  assert.equal(mergeDuplicateTopics(db), 2);
  assert.deepEqual(db.prepare("SELECT id, state, kinds, log FROM topics ORDER BY id").all().map((r) => ({ ...r })), [
    { id: first, state: "triaged", kinds: "assigned,status", log: "2026-12-21T10:00:00Z log\n2026-12-21T12:00:00Z log\n2026-12-22T13:00:00Z log" },
    { id: other, state: "done", kinds: "assigned", log: "2026-12-20T10:00:00Z log" },
  ]);
  assert.deepEqual(db.prepare("SELECT DISTINCT topic_id FROM prs").all().map((r) => r.topic_id), [first]);
  assert.equal(db.prepare("SELECT topic_id FROM agents").get().topic_id, first);
  assert.equal(db.prepare("SELECT text FROM topic_notes").get().text, "mine");
  assert.equal(db.prepare("SELECT topic_id FROM reminders").get().topic_id, first);
  assert.throws(() => add("pg", "triaged", "x"), /UNIQUE/);
  assert.equal(mergeDuplicateTopics(db), 0, "once");
});
