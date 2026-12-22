// Where a ticket's code stands before it has a PR: its agent's branch, how many commits it holds, whether it is pushed.
// Read with git in the agent's worktree (read only), when the app shows the ticket: the side column then says « pas
// encore de PR, branche locale, 2 commits » instead of an empty space the user has to ask about.
import { execFile } from "node:child_process";

const git = (cwd, args) => new Promise((resolve) =>
  execFile("git", ["-C", cwd, ...args], { timeout: 4000 }, (err, out) => resolve(err ? null : String(out).trim())));

// { name, ahead, pushed, unpushed }: name null on a detached HEAD (the worktree as made, no branch yet); ahead, its
// commits not on the remote's main branch; pushed, whether it has an upstream; unpushed, its commits not on it.
// null: no git there.
export const branchOf = async (cwd, run = git) => {
  if (!cwd || (await run(cwd, ["rev-parse", "--git-dir"])) == null) return null;
  const head = await run(cwd, ["rev-parse", "--abbrev-ref", "HEAD"]);
  const name = head && head !== "HEAD" ? head : null;
  let base = null;
  for (const ref of ["origin/HEAD", "origin/master", "origin/main"]) {
    if ((await run(cwd, ["rev-parse", "--verify", "--quiet", ref])) != null) { base = ref; break; }
  }
  const ahead = base ? Number(await run(cwd, ["rev-list", "--count", `${base}..HEAD`])) || 0 : 0;
  const upstream = name ? await run(cwd, ["rev-parse", "--abbrev-ref", "@{u}"]) : null;
  const unpushed = upstream ? Number(await run(cwd, ["rev-list", "--count", "@{u}..HEAD"])) || 0 : ahead;
  return { name, ahead, pushed: upstream != null, unpushed };
};

// The worktree to read for a ticket: its newest live fix or chat agent's, else its newest one's.
export const ticketCwd = (db, topicId) => db.prepare(`SELECT cwd FROM agents WHERE topic_id = ? AND host = 'engine'
  AND kind IN ('fix', 'chat') AND cwd IS NOT NULL ORDER BY status <> 'ended' DESC, id DESC LIMIT 1`).get(topicId)?.cwd ?? null;
