// One git worktree per ticket, from a freshly fetched base branch, so agents on different tickets never share a checkout.
// Kept when the ticket ends; removed 30 days after it is finished, unless it holds work (cleanup.mjs). from: another ticket's worktree to start from its HEAD (a
// pilot's ticket that builds on one touching the same code: its PR then follows the first, with no conflict).
import { execFile } from "node:child_process";
import { existsSync, mkdirSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { baseBranch, repoDir, worktreesDir } from "../config.mjs";

const git = promisify(execFile);

// The branch worktrees start from: NOTION_INBOX_BRANCH (config "branch"), else the remote's default branch.
const defaultBranch = async (repo) => {
  if (process.env.NOTION_INBOX_BRANCH) return baseBranch();
  const head = await git("git", ["-C", repo, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).then((r) => r.stdout.trim(), () => "");
  return head.replace(/^origin\//, "") || baseBranch();
};

export const worktreePath = (topicId, root = worktreesDir()) => join(root, `ticket-${topicId}`);

export const ensureWorktree = async (topicId, {
  repo = repoDir({ required: true }),
  root = worktreesDir(),
  branch = null,
  from = null,
} = {}) => {
  const dir = worktreePath(topicId, root);
  if (existsSync(dir)) return dir;
  branch ??= await defaultBranch(repo);
  mkdirSync(root, { recursive: true });
  if (from) {
    const { stdout } = await git("git", ["-C", from, "rev-parse", "HEAD"]);
    await git("git", ["-C", repo, "worktree", "add", "--quiet", "--detach", dir, stdout.trim()]);
    return dir;
  }
  await git("git", ["-C", repo, "fetch", "--quiet", "origin", branch]);
  // Detached: the agent names its branch (fix/…, feat/…) when it has something to commit.
  await git("git", ["-C", repo, "worktree", "add", "--quiet", "--detach", dir, `origin/${branch}`]);
  return dir;
};
