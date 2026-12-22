import { test } from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { openDb } from "../notion.mjs";
import { branchOf, ticketCwd } from "./branch.mjs";

const git = (cwd, ...args) => execFileSync("git", ["-C", cwd, ...args], { stdio: "pipe", env: { ...process.env, GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t" } });

test("a ticket's branch before its PR: detached, local with commits, pushed", async () => {
  const dir = mkdtempSync(join(tmpdir(), "branch-"));
  const remote = join(dir, "remote.git");
  const wt = join(dir, "wt");
  execFileSync("git", ["init", "-q", "--bare", "-b", "master", remote]);
  execFileSync("git", ["clone", "-q", remote, wt], { stdio: "pipe" });
  git(wt, "commit", "-q", "--allow-empty", "-m", "init");
  git(wt, "push", "-q", "origin", "master");
  git(wt, "checkout", "-q", "--detach");
  assert.deepEqual(await branchOf(wt), { name: null, ahead: 0, pushed: false, unpushed: 0 }, "the worktree as made: no branch yet");
  git(wt, "checkout", "-q", "-b", "fix/cursor");
  git(wt, "commit", "-q", "--allow-empty", "-m", "a");
  git(wt, "commit", "-q", "--allow-empty", "-m", "b");
  assert.deepEqual(await branchOf(wt), { name: "fix/cursor", ahead: 2, pushed: false, unpushed: 2 });
  git(wt, "push", "-q", "-u", "origin", "fix/cursor");
  git(wt, "commit", "-q", "--allow-empty", "-m", "c");
  assert.deepEqual(await branchOf(wt), { name: "fix/cursor", ahead: 3, pushed: true, unpushed: 1 });
  assert.equal(await branchOf(join(dir, "nowhere")), null);
  assert.equal(await branchOf(null), null);
});

test("the worktree read for a ticket: its live fix or chat agent's first", () => {
  const db = openDb(join(mkdtempSync(join(tmpdir(), "branch-")), "inbox.db"));
  const add = db.prepare("INSERT INTO agents (id, topic_id, kind, session_id, started_at, status, host, cwd) VALUES (?, 7, ?, 's', 'x', ?, 'engine', ?)");
  add.run(1, "fix", "input", "/wt/a");
  add.run(2, "chat", "ended", "/wt/b");
  add.run(3, "analyse", "input", "/wt/c");
  assert.equal(ticketCwd(db, 7), "/wt/a");
  assert.equal(ticketCwd(db, 8), null);
});
