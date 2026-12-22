import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb } from "./notion.mjs";

// ticket-action.sh json against a throwaway inbox.db.
const setup = () => {
  const dir = mkdtempSync(join(tmpdir(), "inbox-json-"));
  const db = openDb(join(dir, "inbox.db"));
  const feed = () => {
    const r = spawnSync("./ticket-action.sh", ["json"], {
      encoding: "utf8",
      env: { ...process.env, NOTION_INBOX_DB: join(dir, "inbox.db") },
    });
    assert.equal(r.status, 0, r.stderr);
    return JSON.parse(r.stdout);
  };
  return { db, feed };
};
const topic = (db, { title, state = "triaged", event = null, seen = null, at = "2026-12-01T10:00:00Z" }) =>
  db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at, event_at, seen_at, last_kind)
    VALUES (?, ?, 'u', 'comment', ?, ?, 'x', ?, ?, ?, 'comment') RETURNING id`)
    .get(title, title, `${at} comment: Léa a commenté\n`, state, at, event, seen).id;

test("json splits open topics into the list's sections and order, old closed ones left out", () => {
  const { db, feed } = setup();
  const todo = topic(db, { title: "todo", at: "2026-12-02T10:00:00Z" });
  const old = topic(db, { title: "old todo", at: "2026-12-01T10:00:00Z" });
  const doing = topic(db, { title: "doing", state: "doing" });
  const unread = topic(db, { title: "unread", event: "2026-12-03T10:00:00Z", seen: "2026-12-02T10:00:00Z" });
  topic(db, { title: "done long ago", state: "done", at: "2020-01-01T10:00:00Z" });
  const { topics } = feed();
  assert.deepEqual(topics.map((t) => [t.id, t.section, t.unread]), [
    [unread, "you", true], [todo, "todo", false], [old, "todo", false], [doing, "doing", false],
  ]);
  assert.match(topics[0].log, /comment: Léa a commenté/);
});

test("an engine agent waiting puts its ticket in À toi, one from before the engine never; agents come best first, with PRs", () => {
  const { db, feed } = setup();
  const id = topic(db, { title: "fix", state: "doing" });
  db.exec(`INSERT INTO agents (topic_id, kind, session_id, host, started_at, status, status_at) VALUES
      (${id}, 'analyse', 's1', NULL, 'x', 'input', '2026-12-04T10:00:00Z'),
      (${id}, 'fix', 's2', 'engine', 'x', 'input', '2026-12-04T10:00:00Z');
    INSERT INTO prs (url, number, topic_id, created_at) VALUES ('https://gh/pull/7', 7, ${id}, 'x');`);
  const [t] = feed().topics;
  assert.equal(t.section, "you");
  assert.deepEqual(t.agents.map((a) => [a.kind, a.rank, a.status_at]), [["fix", 5, "2026-12-04T10:00:00Z"], ["analyse", 1, "2026-12-04T10:00:00Z"]]);
  assert.deepEqual(t.prs.map(({ number, url }) => ({ number, url })), [{ number: 7, url: "https://gh/pull/7" }]);
});

test("an engine agent counts as live until it ended", () => {
  const { db, feed } = setup();
  const id = topic(db, { title: "ide", state: "doing" });
  db.exec(`INSERT INTO agents (topic_id, kind, session_id, host, started_at, status, status_at) VALUES
      (${id}, 'fix', 's1', 'engine', 'x', 'working', 'x'),
      (${id}, 'analyse', 's2', 'engine', 'x', 'ended', 'x');`);
  assert.deepEqual(feed().topics[0].agents.map((a) => [a.kind, a.rank]), [["fix", 3], ["analyse", 1]]);
});

test("prompt gives an engine agent's first message", () => {
  const { db } = setup();
  const id = topic(db, { title: "p" });
  const run = (kind, env = {}) => spawnSync("./ticket-action.sh", ["prompt", String(id), kind], {
    encoding: "utf8", env: { ...process.env, NOTION_INBOX_DB: db.location(), ...env },
  });
  assert.match(run("analyse").stdout, /^Analyse le ticket Notion u \(topic inbox #\d+\)/);
  assert.match(run("analyse").stdout, /Termine en me demandant si je lance la correction\.$/);
  assert.match(run("fix").stdout, /^Corrige le ticket Notion u \(topic inbox #\d+\)\. .*test de régression.*sans mon go\.$/);
  assert.equal(run("deploy").status, 1);
  // The user's own fix command (config "commands.fix"): the fix agent starts with it and the URL, the analysis names it.
  const dir = mkdtempSync(join(tmpdir(), "inbox-config-"));
  writeFileSync(join(dir, "config.json"), JSON.stringify({ commands: { fix: "/ticket" } }));
  const own = { CREW_CONFIG: join(dir, "config.json") };
  assert.equal(run("fix", own).stdout, "/ticket u");
  assert.match(run("analyse", own).stdout, /si je lance \/ticket\.$/);
});

test("json on an empty inbox gives an empty list", () => {
  const { feed } = setup();
  assert.deepEqual(feed().topics, []);
});

test("closed topics come last: recent ones, and old ones with a PR so a PR number finds them", () => {
  const { db, feed } = setup();
  const open = topic(db, { title: "open" });
  const recent = topic(db, { title: "recent", state: "ignored", at: new Date().toISOString() });
  const withPr = topic(db, { title: "old with PR", state: "done", at: "2020-01-01T10:00:00Z" });
  topic(db, { title: "old", state: "done", at: "2020-01-01T10:00:00Z" });
  db.exec(`INSERT INTO prs (url, number, topic_id, created_at) VALUES ('https://gh/pull/23614', 23614, ${withPr}, 'x')`);
  assert.deepEqual(feed().topics.map((t) => [t.id, t.section]), [[open, "todo"], [withPr, "done"], [recent, "ignored"]]);
});

test("pr-loop's events reach the PR in the feed: state, review, failed check, loop alive", () => {
  const { db, feed } = setup();
  const id = topic(db, { title: "With PR", state: "doing" });
  db.prepare("INSERT INTO prs (url, number, topic_id, created_at) VALUES ('https://github.com/o/r/pull/4242', 4242, ?, 'x')").run(id);
  for (const line of ["STATE OPEN merge=BLOCKED decision=CHANGES_REQUESTED", "CHECK lint FAILURE", "tick"]) {
    const r = spawnSync("./ticket-action.sh", ["pr-event", "4242", line], { encoding: "utf8", env: { ...process.env, NOTION_INBOX_DB: dbPath(db) } });
    assert.equal(r.status, 0, r.stderr);
  }
  const pr = feed().topics.find((t) => t.id === id).prs[0];
  assert.deepEqual({ state: pr.state, checks: pr.checks, review: pr.review, loop: pr.loop, last: pr.loop_event },
    { state: "open", checks: "fail", review: "changes", loop: true, last: "CHECK lint FAILURE" });
});

const dbPath = (db) => db.prepare("PRAGMA database_list").get().file;

test("people: by holds the creator and the bug reporter, people everyone on the ticket; nameless users left out", async () => {
  const { db, feed } = setup();
  const { refreshPeople } = await import("./notion.mjs");
  const id = topic(db, { title: "Retour" });
  db.prepare("UPDATE topics SET creator = 'u-cal' WHERE id = ?").run(id);
  db.prepare("INSERT INTO pages (id, snapshot) VALUES ('Retour', ?)").run(JSON.stringify({
    "Bug reported by": { type: "people", value: ["u-zoe"] }, Dev: { type: "people", value: ["u-alex", "u-hidden"] },
    Status: { type: "status", value: "Open" },
  }));
  const names = { "u-cal": "Sacha Martin", "u-zoe": "Zoé", "u-alex": "Alex" };
  const asked = [];
  const notion = async (path) => {
    asked.push(path);
    const n = names[path.slice(6)];
    if (!n) throw new Error("403");
    return { name: n };
  };
  assert.equal(await refreshPeople(db, notion), 4);
  assert.equal(await refreshPeople(db, notion), 0, "known and recently refused users are not asked again");
  const t = feed().topics.find((x) => x.id === id);
  assert.deepEqual(t.by.sort(), ["Sacha Martin", "Zoé"]);
  assert.deepEqual(t.people.sort(), ["Alex", "Sacha Martin", "Zoé"]);
});
