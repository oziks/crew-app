import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readdirSync, realpathSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { DatabaseSync } from "node:sqlite";
import { openDb } from "../notion.mjs";
import { MIGRATED, USER_KEY, cleanTitle, dayKey, migrateAssistants, recap } from "./assistants.mjs";

const agent = (db, kind, status) => db.prepare(`INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at, status_at)
  VALUES (NULL, ?, 's', 'engine', '/a', ?, 'x', 'x') RETURNING id`).get(kind, status).id;

test("once: the assistants the day change ended come back, after a copy of the database; never again", () => {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "migrate-")));
  const db = openDb(join(dir, "inbox.db"));
  const a73 = agent(db, "assistant", "ended");
  const a75 = agent(db, "assistant", "ended");
  const a92 = agent(db, "assistant", "input");
  const pilot = agent(db, "pilot", "ended");
  const first = migrateAssistants(db, { stamp: "t1" });
  assert.deepEqual(first.reopened, [a73, a75]);
  assert.equal(first.backup, join(dir, "backups", "inbox-t1-before-assistants.db"));
  assert.ok(existsSync(first.backup), "the copy is made before any change");
  const copy = new DatabaseSync(first.backup, { readOnly: true });
  assert.equal(copy.prepare("SELECT status FROM agents WHERE id = ?").get(a75).status, "ended", "the copy holds the rows as they were");
  copy.close();
  const st = (id) => db.prepare("SELECT status FROM agents WHERE id = ?").get(id).status;
  assert.deepEqual([st(a73), st(a75), st(a92), st(pilot)], ["input", "input", "input", "ended"], "only ended assistants, nothing else");
  assert.deepEqual(JSON.parse(db.prepare("SELECT v FROM meta WHERE k = ?").get(MIGRATED).v).reopened, [a73, a75]);

  db.prepare("UPDATE agents SET status = 'ended' WHERE id = ?").run(a73); // the user archives one afterwards
  assert.deepEqual(migrateAssistants(db, { stamp: "t2" }), { reopened: [], backup: null }, "idempotent");
  assert.equal(st(a73), "ended", "an archive of theirs stays archived");
  assert.deepEqual(readdirSync(join(dir, "backups")), ["inbox-t1-before-assistants.db"], "no second copy");
});

test("nothing to reopen: no copy, the flag still set", () => {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "migrate-")));
  const db = openDb(join(dir, "inbox.db"));
  assert.deepEqual(migrateAssistants(db), { reopened: [], backup: null });
  assert.ok(db.prepare("SELECT v FROM meta WHERE k = ?").get(MIGRATED));
  assert.ok(!existsSync(join(dir, "backups")));
});

test("a recap says the last exchanges, Alex's words and Crew's, cut short", () => {
  const events = [
    { type: "context", data: { text: "Tu es l'assistant" } },
    { type: "user", data: { text: "Pourquoi\nles accents ?", from: USER_KEY } },
    { type: "tool", data: { name: "x" } },
    { type: "text", data: { text: "x".repeat(700) } },
  ];
  const r = recap(events).split("\n");
  assert.equal(r[0], "Alex : Pourquoi les accents ?");
  assert.equal(r[1].length, "Crew : ".length + 601);
  assert.equal(recap(Array.from({ length: 30 }, (_, i) => ({ type: "user", data: { text: `m${i}` } }))).split("\n").length, 12);
});

test("titles and days", () => {
  assert.equal(cleanTitle("  Release   Sacha. "), "Release Sacha");
  assert.throws(() => cleanTitle(" "), /empty title/);
  assert.equal(cleanTitle("x".repeat(80)).length, 60);
  assert.equal(dayKey(new Date(2026, 11, 19, 23, 59)), "2026-12-19");
});
