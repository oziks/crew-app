import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { openDb } from "../notion.mjs";
import { cleanup, due } from "./cleanup.mjs";

const git = (cwd, ...args) => execFileSync("git", ["-C", cwd, ...args], { stdio: "pipe" }).toString().trim();
const DAY = 86_400_000;
const NOW = Date.parse("2027-02-01T00:00:00Z");
const ago = (days) => new Date(NOW - days * DAY).toISOString();

// A repo with a remote, its worktrees root holding ticket-<id> worktrees and one of the user's own; a browser dir.
const setup = () => {
  const root = mkdtempSync(join(tmpdir(), "cleanup-"));
  const origin = join(root, "origin.git");
  const repo = join(root, "repo");
  execFileSync("git", ["init", "-q", "--bare", "-b", "master", origin]);
  execFileSync("git", ["clone", "-q", origin, repo], { stdio: "pipe" });
  git(repo, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "init");
  git(repo, "push", "-q", "origin", "HEAD:master");
  const worktrees = join(root, "worktree");
  const browser = join(root, "browser");
  mkdirSync(worktrees);
  const add = (name) => { const dir = join(worktrees, name); git(repo, "worktree", "add", "-q", "--detach", dir, "origin/master"); return dir; };
  const db = openDb(join(root, "inbox.db"));
  const topic = (state, updated, { event = null } = {}) => db.prepare(`INSERT INTO topics (page_id, title, url, kinds, log, state, created_at, updated_at, event_at)
    VALUES (?, 't', 'u', 'assigned', '', ?, 'x', ?, ?) RETURNING id`).get(`p${Math.random()}`, state, updated, event).id;
  const agent = (topicId, status = "ended") => db.prepare(`INSERT INTO agents (topic_id, kind, session_id, host, cwd, status, started_at, status_at)
    VALUES (?, 'fix', 's', 'engine', '/', ?, 'x', 'x') RETURNING id`).get(topicId, status).id;
  const shots = (agentId) => { const d = join(browser, `agent-${agentId}`, "out"); mkdirSync(d, { recursive: true }); writeFileSync(join(d, "a.png"), "x"); return join(browser, `agent-${agentId}`); };
  return { repo, worktrees, browser, db, add, topic, agent, shots };
};

test("a ticket done 30 days ago loses its worktree and screenshots; the ticket and its conversation stay", async () => {
  const s = setup();
  const t = s.topic("done", ago(31));
  const a = s.agent(t);
  s.db.prepare("INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (?, 1, 'text', '{}', ?)").run(a, ago(40));
  const dir = s.add(`ticket-${t}`);
  const mine = s.add("denorm-bulk-leads");
  const out = s.shots(a);

  const dry = await cleanup(s.db, { now: NOW, worktrees: s.worktrees, browser: s.browser, dry: true });
  assert.deepEqual(dry.cleaned, [{ topic_id: t, removed: [dir, out] }]);
  assert.ok(existsSync(dir) && existsSync(out), "a dry run removes nothing");

  const r = await cleanup(s.db, { now: NOW, worktrees: s.worktrees, browser: s.browser });
  assert.deepEqual(r.cleaned, [{ topic_id: t, removed: [dir, out] }]);
  assert.ok(!existsSync(dir) && !existsSync(out));
  assert.ok(!git(s.repo, "worktree", "list").includes(`ticket-${t}`), "git forgets it too");
  assert.ok(existsSync(mine), "Alex's own worktree is never touched");
  assert.equal(s.db.prepare("SELECT count(*) AS n FROM agent_events WHERE agent_id = ?").get(a).n, 1, "the conversation stays");
  assert.deepEqual((await cleanup(s.db, { now: NOW, worktrees: s.worktrees, browser: s.browser })).cleaned, [], "a second pass has nothing left");
});

test("not due: still open, active in the last 30 days (state, Notion, an agent), or an agent at work", () => {
  const s = setup();
  s.topic("doing", ago(90));
  s.topic("done", ago(10));
  s.topic("done", ago(90), { event: ago(5) });
  const talked = s.topic("ignored", ago(90));
  s.db.prepare("INSERT INTO agent_events (agent_id, seq, type, data, at) VALUES (?, 1, 'text', '{}', ?)").run(s.agent(talked), ago(3));
  s.agent(s.topic("done", ago(90)), "working");
  const old = s.topic("ignored", ago(45));
  assert.deepEqual(due(s.db, { now: NOW }).map((t) => t.id), [old]);
});

test("a worktree holding work stays: changed files, unpushed commits; a merged PR's squashed branch goes", async () => {
  const s = setup();
  const dirty = s.topic("done", ago(60));
  writeFileSync(join(s.add(`ticket-${dirty}`), "wip.txt"), "x");
  const ahead = s.topic("done", ago(60));
  git(s.add(`ticket-${ahead}`), "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "wip");
  const merged = s.topic("done", ago(60));
  const mergedDir = s.add(`ticket-${merged}`);
  git(mergedDir, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "fix");
  s.db.prepare("INSERT INTO prs (url, number, topic_id, created_at, state) VALUES ('https://github.com/o/r/pull/1', 1, ?, 'x', 'merged')").run(merged);

  const r = await cleanup(s.db, { now: NOW, worktrees: s.worktrees, browser: s.browser });
  assert.deepEqual(r.skipped.map((x) => [x.topic_id, x.reason]), [[dirty, "fichiers modifiés"], [ahead, "1 commit non poussé"]]);
  assert.deepEqual(r.cleaned.map((x) => x.topic_id), [merged]);
  assert.ok(existsSync(join(s.worktrees, `ticket-${dirty}`)) && existsSync(join(s.worktrees, `ticket-${ahead}`)) && !existsSync(mergedDir));
});

test("the TTL is Alex's setting: another number of days, 0 for never, nothing else accepted", async () => {
  const { saveSettings } = await import("./reminders.mjs");
  const s = setup();
  const t = s.topic("done", ago(10));
  const dir = s.add(`ticket-${t}`);
  const run = () => cleanup(s.db, { now: NOW, worktrees: s.worktrees, browser: s.browser, dry: true });
  assert.equal((await run()).days, 30, "30 by default");
  assert.deepEqual((await run()).cleaned, []);
  saveSettings(s.db, { "cleanup.days": "7" });
  assert.deepEqual((await run()).cleaned, [{ topic_id: t, removed: [dir] }]);
  saveSettings(s.db, { "cleanup.days": "0" });
  assert.deepEqual(await run(), { dry: true, days: 0, cleaned: [], skipped: [] }, "0: off");
  assert.throws(() => saveSettings(s.db, { "cleanup.days": "-3" }), /nombre de jours/);
  assert.throws(() => saveSettings(s.db, { "cleanup.days": "un mois", "prod.every": "5" }), /nombre de jours/);
  assert.equal(saveSettings(s.db, {})["prod.every"], "10", "a refused value saves nothing of the same call");
});
