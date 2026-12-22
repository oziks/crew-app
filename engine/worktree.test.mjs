import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { test } from "node:test";
import { ensureWorktree } from "./worktree.mjs";

const git = (cwd, ...args) => execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8" }).trim();

test("ensureWorktree checks out the fetched origin master, detached, once per ticket", async () => {
  const dir = mkdtempSync(join(tmpdir(), "wt-"));
  const origin = join(dir, "origin");
  const repo = join(dir, "repo");
  execFileSync("git", ["init", "-q", "-b", "master", origin]);
  writeFileSync(join(origin, "a.txt"), "1");
  git(origin, "add", ".");
  git(origin, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "one");
  execFileSync("git", ["clone", "-q", origin, repo]);
  writeFileSync(join(origin, "a.txt"), "2"); // master moved since the clone: the worktree must start from it
  git(origin, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qam", "two");

  const path = await ensureWorktree(42, { repo, root: join(dir, "worktrees") });
  assert.equal(path, join(dir, "worktrees", "ticket-42"));
  assert.equal(git(path, "log", "-1", "--format=%s"), "two");
  assert.equal(git(path, "rev-parse", "--abbrev-ref", "HEAD"), "HEAD");

  writeFileSync(join(path, "wip.txt"), "x"); // a second call keeps the agent's work
  assert.equal(await ensureWorktree(42, { repo, root: join(dir, "worktrees") }), path);
  assert.match(git(path, "status", "--porcelain"), /wip\.txt/);
});

test("ensureWorktree from another worktree starts at its HEAD, its local commits included", async () => {
  const dir = mkdtempSync(join(tmpdir(), "wt-"));
  const origin = join(dir, "origin");
  const repo = join(dir, "repo");
  execFileSync("git", ["init", "-q", "-b", "master", origin]);
  writeFileSync(join(origin, "a.txt"), "1");
  git(origin, "add", ".");
  git(origin, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "one");
  execFileSync("git", ["clone", "-q", origin, repo]);
  const first = await ensureWorktree(1, { repo, root: join(dir, "worktrees") });
  writeFileSync(join(first, "a.txt"), "fix");
  git(first, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qam", "first fix");
  const second = await ensureWorktree(2, { repo, root: join(dir, "worktrees"), from: first });
  assert.equal(git(second, "log", "-1", "--format=%s"), "first fix");
});
